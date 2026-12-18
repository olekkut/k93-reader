#import "K93PageStageController.h"
#import "K93GlassAssetFactory.h"
#import <math.h>

NSString * const K93PageTurnModeDidChangeNotification = @"K93PageTurnModeDidChangeNotification";
static NSString * const kK93PageTurnModeDefaultsKey = @"K93PrefPageTurnMode";

static UIImage *k93_paperEdgeGradientStrip(BOOL isDark) {
    /* 12x1 px horizontal gradient strip = 48 bytes RAM, stretched vertically with zero CA drop shadows. */
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(12.0, 1.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGFloat maxAlpha = isDark ? 0.34f : 0.18f;
    CGFloat midAlpha = isDark ? 0.14f : 0.07f;
    NSArray *colors = @[
        (__bridge id)[UIColor colorWithWhite:0.0 alpha:maxAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:0.0 alpha:midAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:0.0 alpha:0.0].CGColor
    ];
    const CGFloat locs[3] = { 0.0f, 0.35f, 1.0f };
    CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locs);
    CGContextDrawLinearGradient(ctx, grad, CGPointMake(0.0, 0.0), CGPointMake(12.0, 0.0), 0);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

@interface K93PageStageController () <UIGestureRecognizerDelegate> {
    K93PageStageState _state;
    BOOL _suppressScrollCallbacks;
    BOOL _pendingAnimatedSlideCommit;
    NSInteger _pendingAnimatedTargetPage;
    CGFloat _pinchStartScale;
    CGPoint _pinchAnchorUnzoomed;
    CGPoint _pinchLastStagePoint;
    BOOL _hasPinchLastStagePoint;
}
@property (nonatomic, strong, readwrite) UIView *stageView;
@property (nonatomic, strong, readwrite) UIScrollView *scrollView;
@property (nonatomic, strong, readwrite) UIPinchGestureRecognizer *continuousPinchRecognizer;
@property (nonatomic, strong, readwrite) UIButton *zoomResetBadgeButton;
@property (nonatomic, assign, readwrite) CGFloat continuousZoomScale;
@property (nonatomic, strong) UIView *topStatusBarGuardView;
@property (nonatomic, strong) NSMutableArray<id> *slotViews; /* 3 entries: UIView or NSNull */
@property (nonatomic, strong) UIImageView *edgeGradientView;
@property (nonatomic, strong) K93Theme *theme;
@end

@implementation K93PageStageController

+ (K93PageTurnMode)savedPageTurnMode {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:kK93PageTurnModeDefaultsKey] == nil) {
        return K93PageTurnModeSlide;
    }
    return k93_page_turn_mode_normalize((int32_t)[ud integerForKey:kK93PageTurnModeDefaultsKey]);
}

+ (void)setSavedPageTurnMode:(K93PageTurnMode)mode {
    K93PageTurnMode norm = k93_page_turn_mode_normalize((int32_t)mode);
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)norm forKey:kK93PageTurnModeDefaultsKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:K93PageTurnModeDidChangeNotification
                                                        object:nil
                                                      userInfo:@{ @"mode": @((NSInteger)norm) }];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super init];
    if (self) {
        CGRect safeFrame = CGRectIsEmpty(frame) ? CGRectMake(0.0, 0.0, 768.0, 1024.0) : frame;
        _theme = [K93Theme currentGlobalTheme];
        _interactiveScrollEnabled = YES;
        _verticalPageGap = K93_PAGE_STAGE_DEFAULT_GAP_PX;
        _continuousScrollTopInset = 20.0;
        _continuousZoomEnabled = NO;
        _continuousZoomScale = 1.0;
        _maxContinuousZoomScale = 4.0;

        k93_page_stage_init(&_state,
                            [K93PageStageController savedPageTurnMode],
                            0,
                            (float)CGRectGetWidth(safeFrame),
                            (float)CGRectGetHeight(safeFrame));

        _slotViews = [NSMutableArray arrayWithCapacity:K93_PAGE_STAGE_MAX_SLOTS];
        for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
            [_slotViews addObject:[NSNull null]];
        }

        _stageView = [[UIView alloc] initWithFrame:safeFrame];
        _stageView.clipsToBounds = YES;
        _stageView.backgroundColor = _theme.canvasColor;

        _scrollView = [[UIScrollView alloc] initWithFrame:_stageView.bounds];
        _scrollView.delegate = self;
        _scrollView.backgroundColor = _theme.canvasColor;
        _scrollView.clipsToBounds = YES;
        _scrollView.directionalLockEnabled = YES;
        _scrollView.scrollsToTop = NO;
        _scrollView.decelerationRate = UIScrollViewDecelerationRateNormal;
        [_stageView addSubview:_scrollView];

        _edgeGradientView = [[UIImageView alloc] initWithImage:k93_paperEdgeGradientStrip(_theme.isDark)];
        _edgeGradientView.contentMode = UIViewContentModeScaleToFill;
        _edgeGradientView.userInteractionEnabled = NO;
        _edgeGradientView.hidden = YES;
        [_scrollView addSubview:_edgeGradientView];

        /* 20 px opaque canvas guard at top of Continuous Scroll so text never collides with iOS status bar */
        _topStatusBarGuardView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, CGRectGetWidth(safeFrame), _continuousScrollTopInset)];
        _topStatusBarGuardView.backgroundColor = _theme.canvasColor;
        _topStatusBarGuardView.userInteractionEnabled = NO;
        _topStatusBarGuardView.hidden = YES;
        [_stageView addSubview:_topStatusBarGuardView];

        /* Stage-wide pinch-to-zoom for Continuous Vertical Scroll (1.0x..4.0x, decoupled from page lock) */
        _continuousPinchRecognizer = [[UIPinchGestureRecognizer alloc] initWithTarget:self
                                                                               action:@selector(handleContinuousPinch:)];
        _continuousPinchRecognizer.delegate = self;
        _continuousPinchRecognizer.enabled = NO;
        [_scrollView addGestureRecognizer:_continuousPinchRecognizer];

        /* Quick 1x reset badge shown whenever continuousZoomScale > 1.05 */
        _zoomResetBadgeButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _zoomResetBadgeButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:12.0]
            ?: [UIFont boldSystemFontOfSize:12.0];
        _zoomResetBadgeButton.contentEdgeInsets = UIEdgeInsetsMake(0.0, 12.0, 0.0, 12.0);
        _zoomResetBadgeButton.accessibilityLabel = @"Reset zoom to 1x";
        [_zoomResetBadgeButton setTitle:@"1x" forState:UIControlStateNormal];
        [_zoomResetBadgeButton addTarget:self
                                  action:@selector(handleZoomResetBadgeTapped)
                        forControlEvents:UIControlEventTouchUpInside];
        _zoomResetBadgeButton.hidden = YES;
        [_stageView addSubview:_zoomResetBadgeButton];

        [self applyTheme:_theme];
        [self configureScrollViewForCurrentMode];
    }
    return self;
}

- (void)dealloc {
    _scrollView.delegate = nil;
    _continuousPinchRecognizer.delegate = nil;
    [self evictAllSlots];
}

#pragma mark - Helpers

- (CGFloat)effectiveContinuousZoom {
    if (_state.mode == K93PageTurnModeScroll && self.continuousZoomEnabled) {
        return MAX(1.0, MIN(self.maxContinuousZoomScale, self.continuousZoomScale));
    }
    return 1.0;
}

- (CGFloat)activeScrollTopInset {
    if (_state.mode == K93PageTurnModeScroll) {
        return MAX(0.0, floor(self.continuousScrollTopInset));
    }
    return 0.0;
}

- (void)updateZoomResetBadge {
    BOOL show = (_state.mode == K93PageTurnModeScroll &&
                 self.continuousZoomEnabled &&
                 !self.zoomResetBadgeSuppressed &&
                 self.continuousZoomScale > 1.05);
    self.zoomResetBadgeButton.hidden = !show;
    if (show) {
        NSString *title = [NSString stringWithFormat:@"%.1fx | 1x", (double)self.continuousZoomScale];
        [self.zoomResetBadgeButton setTitle:title forState:UIControlStateNormal];
        CGFloat topY = [self activeScrollTopInset] + 10.0;
        CGSize fit = [self.zoomResetBadgeButton sizeThatFits:CGSizeMake(140.0, 34.0)];
        CGFloat w = floor(MAX(64.0, fit.width));
        self.zoomResetBadgeButton.frame = CGRectMake(16.0, floor(topY), w, 34.0);
        [self.stageView bringSubviewToFront:self.zoomResetBadgeButton];
    }
}

#pragma mark - Properties

- (K93PageTurnMode)turnMode {
    return _state.mode;
}

- (void)setTurnMode:(K93PageTurnMode)turnMode {
    K93PageTurnMode norm = k93_page_turn_mode_normalize((int32_t)turnMode);
    if (_state.mode == norm) {
        [self configureScrollViewForCurrentMode];
        return;
    }
    _pendingAnimatedSlideCommit = NO;
    if (norm != K93PageTurnModeScroll && fabs(self.continuousZoomScale - 1.0) > 0.001) {
        self.continuousZoomScale = 1.0;
    }
    K93PageSlotDelta delta;
    k93_page_stage_set_mode(&_state, norm, &delta);
    [self applySlotDelta:&delta];
    [self configureScrollViewForCurrentMode];
    [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
    [self applySlotFramesToViews];
    [self updateZoomResetBadge];
}

- (BOOL)rightToLeft {
    return (_state.rtl != 0);
}

- (void)setRightToLeft:(BOOL)rightToLeft {
    k93_page_stage_set_rtl(&_state, rightToLeft ? 1 : 0);
    if (_state.mode == K93PageTurnModeSlide) {
        [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
        [self applySlotFramesToViews];
    }
}

- (void)setVerticalPageGap:(CGFloat)verticalPageGap {
    _verticalPageGap = MAX(0.0, floor(verticalPageGap));
    k93_page_stage_set_viewport(&_state,
                                _state.viewport_width,
                                _state.viewport_height,
                                (float)_verticalPageGap);
    if (_state.mode == K93PageTurnModeScroll) {
        [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
        [self applySlotFramesToViews];
    }
}

- (void)setContinuousScrollTopInset:(CGFloat)continuousScrollTopInset {
    CGFloat clamped = MAX(0.0, floor(continuousScrollTopInset));
    if (fabs(_continuousScrollTopInset - clamped) < 0.5) return;
    _continuousScrollTopInset = clamped;
    [self configureScrollViewForCurrentMode];
    if (_state.mode == K93PageTurnModeScroll) {
        [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
        [self updateZoomResetBadge];
    }
}

- (void)setContinuousZoomEnabled:(BOOL)continuousZoomEnabled {
    _continuousZoomEnabled = continuousZoomEnabled;
    if (!continuousZoomEnabled && fabs(self.continuousZoomScale - 1.0) > 0.001) {
        self.continuousZoomScale = 1.0;
    }
    [self configureScrollViewForCurrentMode];
    if (_state.mode == K93PageTurnModeScroll) {
        [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
        [self applySlotFramesToViews];
    }
    [self updateZoomResetBadge];
}

- (void)setMaxContinuousZoomScale:(CGFloat)maxContinuousZoomScale {
    _maxContinuousZoomScale = MAX(1.0, MIN(8.0, maxContinuousZoomScale));
    if (self.continuousZoomScale > _maxContinuousZoomScale) {
        [self setContinuousZoomScale:_maxContinuousZoomScale animated:NO];
    }
}

- (void)setZoomResetBadgeSuppressed:(BOOL)zoomResetBadgeSuppressed {
    _zoomResetBadgeSuppressed = zoomResetBadgeSuppressed;
    [self updateZoomResetBadge];
}

- (void)setInteractiveScrollEnabled:(BOOL)interactiveScrollEnabled {
    _interactiveScrollEnabled = interactiveScrollEnabled;
    [self configureScrollViewForCurrentMode];
}

- (NSInteger)currentPageIndex {
    return (NSInteger)_state.current_page;
}

- (NSInteger)totalPageCount {
    return (NSInteger)_state.total_pages;
}

- (NSInteger)residentSlotCount {
    return (NSInteger)_state.resident_count;
}

- (NSInteger)peakResidentSlotCount {
    return (NSInteger)_state.peak_resident_count;
}

#pragma mark - Theme & Layout

- (void)applyTheme:(K93Theme *)theme {
    if (!theme) return;
    self.theme = theme;
    self.stageView.backgroundColor = theme.canvasColor;
    self.scrollView.backgroundColor = theme.canvasColor;
    self.topStatusBarGuardView.backgroundColor = theme.canvasColor;
    self.scrollView.indicatorStyle = theme.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleBlack;
    self.edgeGradientView.image = k93_paperEdgeGradientStrip(theme.isDark);

    UIImage *pillBg = [K93GlassAssetFactory capsulePillImageForTheme:theme];
    [self.zoomResetBadgeButton setBackgroundImage:pillBg forState:UIControlStateNormal];
    [self.zoomResetBadgeButton setTitleColor:theme.accentOnGlassColor forState:UIControlStateNormal];
}

- (void)layoutInFrame:(CGRect)frame {
    CGRect snapped = CGRectMake(floor(frame.origin.x),
                                floor(frame.origin.y),
                                MAX(1.0, floor(frame.size.width)),
                                MAX(1.0, floor(frame.size.height)));
    BOOL sizeChanged = !CGSizeEqualToSize(self.stageView.bounds.size, snapped.size);
    self.stageView.frame = snapped;
    self.scrollView.frame = self.stageView.bounds;

    CGFloat topIns = [self activeScrollTopInset];
    self.topStatusBarGuardView.frame = CGRectMake(0.0, 0.0, snapped.size.width, topIns);
    [self.stageView bringSubviewToFront:self.topStatusBarGuardView];
    [self updateZoomResetBadge];

    if (sizeChanged || fabs((double)_state.viewport_width - (double)snapped.size.width) > 0.5 ||
        fabs((double)_state.viewport_height - (double)snapped.size.height) > 0.5) {
        k93_page_stage_set_viewport(&_state,
                                    (float)snapped.size.width,
                                    (float)snapped.size.height,
                                    (float)self.verticalPageGap);
        [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
        [self applySlotFramesToViews];
    }
}

- (void)configureScrollViewForCurrentMode {
    if (_state.mode == K93PageTurnModeInstant) {
        self.scrollView.scrollEnabled = NO;
        self.scrollView.pagingEnabled = NO;
        self.scrollView.alwaysBounceHorizontal = NO;
        self.scrollView.alwaysBounceVertical = NO;
        self.scrollView.showsHorizontalScrollIndicator = NO;
        self.scrollView.showsVerticalScrollIndicator = NO;
        self.scrollView.directionalLockEnabled = YES;
        self.scrollView.contentInset = UIEdgeInsetsZero;
        self.scrollView.scrollIndicatorInsets = UIEdgeInsetsZero;
        self.edgeGradientView.hidden = YES;
        self.topStatusBarGuardView.hidden = YES;
        self.continuousPinchRecognizer.enabled = NO;
    } else if (_state.mode == K93PageTurnModeSlide) {
        self.scrollView.scrollEnabled = self.interactiveScrollEnabled && (_state.total_pages > 1);
        self.scrollView.pagingEnabled = YES;
        self.scrollView.alwaysBounceHorizontal = (_state.total_pages > 1);
        self.scrollView.alwaysBounceVertical = NO;
        self.scrollView.showsHorizontalScrollIndicator = NO;
        self.scrollView.showsVerticalScrollIndicator = NO;
        self.scrollView.directionalLockEnabled = YES;
        self.scrollView.contentInset = UIEdgeInsetsZero;
        self.scrollView.scrollIndicatorInsets = UIEdgeInsetsZero;
        self.topStatusBarGuardView.hidden = YES;
        self.continuousPinchRecognizer.enabled = NO;
    } else {
        CGFloat z = [self effectiveContinuousZoom];
        CGFloat topIns = [self activeScrollTopInset];
        self.scrollView.scrollEnabled = self.interactiveScrollEnabled && (_state.total_pages > 0);
        self.scrollView.pagingEnabled = NO;
        self.scrollView.alwaysBounceHorizontal = (z > 1.01);
        self.scrollView.alwaysBounceVertical = YES;
        self.scrollView.showsHorizontalScrollIndicator = (z > 1.01);
        self.scrollView.showsVerticalScrollIndicator = YES;
        self.scrollView.directionalLockEnabled = (z <= 1.01);
        self.scrollView.contentInset = UIEdgeInsetsMake(topIns, 0.0, 0.0, 0.0);
        self.scrollView.scrollIndicatorInsets = UIEdgeInsetsMake(topIns, 0.0, 0.0, 0.0);
        self.edgeGradientView.hidden = YES;
        self.topStatusBarGuardView.hidden = (topIns < 1.0);
        self.topStatusBarGuardView.frame = CGRectMake(0.0, 0.0, floor(CGRectGetWidth(self.stageView.bounds)), topIns);
        [self.stageView bringSubviewToFront:self.topStatusBarGuardView];
        self.continuousPinchRecognizer.enabled = self.continuousZoomEnabled && self.interactiveScrollEnabled && (_state.total_pages > 0);
    }
    [self updateZoomResetBadge];
}

- (void)syncScrollViewContentGeometryAndOffsetForCurrentPage {
    _suppressScrollCallbacks = YES;
    CGFloat vw = (CGFloat)_state.viewport_width;
    CGFloat vh = (CGFloat)_state.viewport_height;

    if (_state.mode == K93PageTurnModeInstant) {
        self.scrollView.contentSize = CGSizeMake(vw, vh);
        self.scrollView.contentOffset = CGPointZero;
    } else if (_state.mode == K93PageTurnModeSlide) {
        CGFloat cw = MAX(vw, (CGFloat)k93_page_stage_slide_content_width(&_state));
        CGFloat restX = (CGFloat)k93_page_stage_slide_rest_offset_x(&_state);
        self.scrollView.contentSize = CGSizeMake(cw, vh);
        self.scrollView.contentOffset = CGPointMake(restX, 0.0);
        self.edgeGradientView.hidden = YES;
    } else {
        CGFloat z = [self effectiveContinuousZoom];
        CGFloat topIns = [self activeScrollTopInset];
        CGFloat baseH = MAX(vh, (CGFloat)k93_page_stage_scroll_content_height(&_state));
        CGFloat scaledW = floor(vw * z);
        CGFloat scaledH = floor(baseH * z);
        CGFloat targetY = floor((CGFloat)k93_page_stage_scroll_offset_y_for_page(&_state, _state.current_page) * z) - topIns;
        CGFloat minY = -topIns;
        CGFloat maxY = MAX(minY, scaledH - vh);
        targetY = MAX(minY, MIN(targetY, maxY));

        CGFloat maxX = MAX(0.0, scaledW - vw);
        CGFloat curX = (z > 1.01) ? MAX(0.0, MIN(self.scrollView.contentOffset.x, maxX)) : 0.0;
        self.scrollView.contentSize = CGSizeMake(scaledW, scaledH);
        self.scrollView.contentOffset = CGPointMake(curX, targetY);
    }
    _suppressScrollCallbacks = NO;
}

#pragma mark - Unified Continuous Scroll Pinch-to-Zoom (1.0x..4.0x)

- (void)applyContinuousZoomScale:(CGFloat)scale
                  anchorUnzoomed:(CGPoint)anchorUnzoomed
                      stagePoint:(CGPoint)stagePoint
                     notifyEnded:(BOOL)notifyEnded {
    if (_state.mode != K93PageTurnModeScroll || !self.continuousZoomEnabled || _state.total_pages <= 0) {
        return;
    }
    CGFloat clamped = MAX(1.0, MIN(self.maxContinuousZoomScale, scale));
    self.continuousZoomScale = clamped;

    CGFloat vw = (CGFloat)_state.viewport_width;
    CGFloat vh = (CGFloat)_state.viewport_height;
    CGFloat topIns = [self activeScrollTopInset];
    CGFloat baseH = MAX(vh, (CGFloat)k93_page_stage_scroll_content_height(&_state));
    CGFloat scaledW = floor(vw * clamped);
    CGFloat scaledH = floor(baseH * clamped);

    CGFloat maxX = MAX(0.0, scaledW - vw);
    CGFloat minY = -topIns;
    CGFloat maxY = MAX(minY, scaledH - vh);

    CGFloat newOffX = MAX(0.0, MIN(maxX, anchorUnzoomed.x * clamped - stagePoint.x));
    CGFloat newOffY = MAX(minY, MIN(maxY, anchorUnzoomed.y * clamped - stagePoint.y));

    _suppressScrollCallbacks = YES;
    self.scrollView.contentSize = CGSizeMake(scaledW, scaledH);
    self.scrollView.contentOffset = CGPointMake(newOffX, newOffY);
    self.scrollView.directionalLockEnabled = (clamped <= 1.01);
    self.scrollView.alwaysBounceHorizontal = (clamped > 1.01);
    self.scrollView.showsHorizontalScrollIndicator = (clamped > 1.01);
    _suppressScrollCallbacks = NO;

    [self applyScrollOffsetY:newOffY notifyDelegate:YES];
    [self updateZoomResetBadge];

    if ([self.delegate respondsToSelector:@selector(pageStage:didChangeContinuousZoomScale:)]) {
        [self.delegate pageStage:self didChangeContinuousZoomScale:clamped];
    }
    if ([self.delegate respondsToSelector:@selector(pageStageDidScroll:)]) {
        [self.delegate pageStageDidScroll:self];
    }
    if (notifyEnded && [self.delegate respondsToSelector:@selector(pageStage:didEndContinuousZoomAtScale:)]) {
        [self.delegate pageStage:self didEndContinuousZoomAtScale:clamped];
    }
}

- (void)setContinuousZoomScale:(CGFloat)scale animated:(BOOL)animated {
    CGPoint centerPt = CGPointMake(CGRectGetMidX(self.stageView.bounds),
                                   CGRectGetMidY(self.stageView.bounds));
    [self setContinuousZoomScale:scale aroundStagePoint:centerPt animated:animated];
}

- (void)setContinuousZoomScale:(CGFloat)scale aroundStagePoint:(CGPoint)stagePoint animated:(BOOL)animated {
    if (_state.mode != K93PageTurnModeScroll || !self.continuousZoomEnabled) return;
    CGFloat oldZ = MAX(1.0, self.continuousZoomScale);
    CGPoint anchor = CGPointMake((self.scrollView.contentOffset.x + stagePoint.x) / oldZ,
                                 (self.scrollView.contentOffset.y + stagePoint.y) / oldZ);
    if (animated) {
        __weak typeof(self) weakSelf = self;
        [UIView animateWithDuration:0.20 animations:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [s applyContinuousZoomScale:scale anchorUnzoomed:anchor stagePoint:stagePoint notifyEnded:NO];
        } completion:^(BOOL finished) {
            (void)finished;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if ([s.delegate respondsToSelector:@selector(pageStageDidScroll:)]) {
                [s.delegate pageStageDidScroll:s];
            }
            if ([s.delegate respondsToSelector:@selector(pageStage:didEndContinuousZoomAtScale:)]) {
                [s.delegate pageStage:s didEndContinuousZoomAtScale:s.continuousZoomScale];
            }
        }];
    } else {
        [self applyContinuousZoomScale:scale anchorUnzoomed:anchor stagePoint:stagePoint notifyEnded:YES];
    }
}

- (void)resetContinuousZoomAnimated:(BOOL)animated {
    [self setContinuousZoomScale:1.0 animated:animated];
}

- (void)handleZoomResetBadgeTapped {
    [self resetContinuousZoomAnimated:YES];
}

- (void)handleContinuousPinch:(UIPinchGestureRecognizer *)gr {
    if (_state.mode != K93PageTurnModeScroll || !self.continuousZoomEnabled || _state.total_pages <= 0) {
        return;
    }
    CGPoint ptInStage = [gr locationInView:self.stageView];
    if (gr.state == UIGestureRecognizerStateBegan) {
        _pinchStartScale = MAX(1.0, self.continuousZoomScale);
        _pinchLastStagePoint = ptInStage;
        _hasPinchLastStagePoint = YES;
        _pinchAnchorUnzoomed = CGPointMake((self.scrollView.contentOffset.x + ptInStage.x) / _pinchStartScale,
                                           (self.scrollView.contentOffset.y + ptInStage.y) / _pinchStartScale);
        if ([self.delegate respondsToSelector:@selector(pageStageWillBeginInteractiveScroll:)]) {
            [self.delegate pageStageWillBeginInteractiveScroll:self];
        }
    } else if (gr.state == UIGestureRecognizerStateChanged) {
        if (gr.numberOfTouches >= 2) {
            _pinchLastStagePoint = ptInStage;
            _hasPinchLastStagePoint = YES;
        }
        CGPoint stablePt = _hasPinchLastStagePoint ? _pinchLastStagePoint : ptInStage;
        CGFloat target = MAX(1.0, MIN(self.maxContinuousZoomScale, _pinchStartScale * gr.scale));
        [self applyContinuousZoomScale:target
                        anchorUnzoomed:_pinchAnchorUnzoomed
                            stagePoint:stablePt
                           notifyEnded:NO];
    } else if (gr.state == UIGestureRecognizerStateEnded ||
               gr.state == UIGestureRecognizerStateCancelled ||
               gr.state == UIGestureRecognizerStateFailed) {
        CGPoint stablePt = _hasPinchLastStagePoint ? _pinchLastStagePoint : ptInStage;
        _hasPinchLastStagePoint = NO;
        CGFloat finalScale = self.continuousZoomScale;
        if (finalScale < 1.04) {
            finalScale = 1.0;
        }
        [self applyContinuousZoomScale:finalScale
                        anchorUnzoomed:_pinchAnchorUnzoomed
                            stagePoint:stablePt
                           notifyEnded:YES];
        if ([self.delegate respondsToSelector:@selector(pageStageDidEndInteractiveScroll:)]) {
            [self.delegate pageStageDidEndInteractiveScroll:self];
        }
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer;
    (void)otherGestureRecognizer;
    return NO;
}

#pragma mark - Slot Lifecycle (Strict Evict-Before-Bind, Max 3 Slots)

- (nullable UIView *)ensureSlotViewForIndex:(int32_t)slotIndex {
    if (slotIndex < 0 || slotIndex >= K93_PAGE_STAGE_MAX_SLOTS) return nil;
    id existing = self.slotViews[(NSUInteger)slotIndex];
    if ([existing isKindOfClass:[UIView class]]) {
        return (UIView *)existing;
    }
    id<K93PageStageDataSource> ds = self.dataSource;
    if (!ds) return nil;
    UIView *created = [ds pageStage:self createPageViewForSlot:(NSInteger)slotIndex];
    if (created) {
        self.slotViews[(NSUInteger)slotIndex] = created;
    }
    return created;
}

- (CGRect)scaledFrameForSlot:(K93PageSlot)s {
    if (_state.mode == K93PageTurnModeScroll) {
        CGFloat z = [self effectiveContinuousZoom];
        return CGRectMake(0.0,
                          floor((CGFloat)s.origin_y * z),
                          floor((CGFloat)s.width * z),
                          floor((CGFloat)s.height * z));
    }
    return CGRectMake(floor((CGFloat)s.origin_x),
                      floor((CGFloat)s.origin_y),
                      floor((CGFloat)s.width),
                      floor((CGFloat)s.height));
}

- (void)applySlotDelta:(const K93PageSlotDelta *)delta {
    if (!delta) return;
    id<K93PageStageDataSource> ds = self.dataSource;

    /* Phase 1: Unbind & detach exiting slots first so <= 3 are ever attached/bound. */
    for (int32_t i = 0; i < delta->evicted_count; i++) {
        int32_t slotIdx = delta->evicted_slots[i];
        int32_t oldPage = delta->evicted_pages[i];
        if (slotIdx < 0 || slotIdx >= K93_PAGE_STAGE_MAX_SLOTS) continue;
        id obj = self.slotViews[(NSUInteger)slotIdx];
        if ([obj isKindOfClass:[UIView class]]) {
            UIView *view = (UIView *)obj;
            if ([ds respondsToSelector:@selector(pageStage:unbindPageView:fromPageIndex:)]) {
                [ds pageStage:self unbindPageView:view fromPageIndex:(NSInteger)oldPage];
            }
            [view removeFromSuperview];
        }
    }

    /* Phase 2: Attach & bind newly entering slots. */
    for (int32_t i = 0; i < delta->bound_count; i++) {
        int32_t slotIdx = delta->bound_slots[i];
        int32_t newPage = delta->bound_pages[i];
        if (slotIdx < 0 || slotIdx >= K93_PAGE_STAGE_MAX_SLOTS) continue;
        UIView *view = [self ensureSlotViewForIndex:slotIdx];
        if (!view) continue;
        K93PageSlot s = _state.slots[slotIdx];
        view.frame = [self scaledFrameForSlot:s];
        if (view.superview != self.scrollView) {
            [self.scrollView insertSubview:view belowSubview:self.edgeGradientView];
        }
        [ds pageStage:self bindPageView:view toPageIndex:(NSInteger)newPage];
    }
}

- (void)applySlotFramesToViews {
    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        K93PageSlot s = _state.slots[i];
        id obj = self.slotViews[(NSUInteger)i];
        if (![obj isKindOfClass:[UIView class]]) continue;
        UIView *view = (UIView *)obj;
        if (s.bound) {
            view.frame = [self scaledFrameForSlot:s];
            if (view.superview != self.scrollView) {
                [self.scrollView insertSubview:view belowSubview:self.edgeGradientView];
            }
        } else if (view.superview != nil) {
            [view removeFromSuperview];
        }
    }
    [self.scrollView bringSubviewToFront:self.edgeGradientView];
}

#pragma mark - Public Data & Navigation API

- (void)reloadDataAndGoToPage:(NSInteger)pageIndex {
    _pendingAnimatedSlideCommit = NO;
    K93PageSlotDelta evictDelta;
    k93_page_stage_evict_all(&_state, &evictDelta);
    [self applySlotDelta:&evictDelta];

    NSInteger count = self.dataSource ? MAX(0, [self.dataSource numberOfPagesInPageStage:self]) : 0;
    _state.total_pages = (int32_t)count;

    K93PageSlotDelta delta;
    k93_page_stage_go_to_page(&_state, (int32_t)MAX(0, pageIndex), &delta);
    [self applySlotDelta:&delta];
    [self configureScrollViewForCurrentMode];
    [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
    [self applySlotFramesToViews];
}

- (void)updateTotalPageCount:(NSInteger)totalPages currentPageIndex:(NSInteger)pageIndex {
    _pendingAnimatedSlideCommit = NO;
    _state.total_pages = (int32_t)MAX(0, totalPages);
    K93PageSlotDelta delta;
    k93_page_stage_go_to_page(&_state, (int32_t)MAX(0, pageIndex), &delta);
    [self applySlotDelta:&delta];
    [self configureScrollViewForCurrentMode];
    [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
    [self applySlotFramesToViews];
}

- (void)goToPageIndex:(NSInteger)pageIndex animated:(BOOL)animated {
    if (_state.total_pages <= 0) return;
    int32_t clamped = (int32_t)MAX(0, MIN(pageIndex, (NSInteger)_state.total_pages - 1));

    if (animated && _state.mode == K93PageTurnModeSlide &&
        abs(clamped - _state.current_page) == 1) {
        int32_t targetSlot = k93_page_stage_find_slot_for_page(&_state, clamped);
        if (targetSlot >= 0) {
            CGFloat targetX = (CGFloat)_state.slots[targetSlot].origin_x;
            _pendingAnimatedSlideCommit = YES;
            _pendingAnimatedTargetPage = (NSInteger)clamped;
            [self updateEdgeGradientForSlideOffsetX:targetX];
            [self.scrollView setContentOffset:CGPointMake(targetX, 0.0) animated:YES];
            return;
        }
    }

    if (animated && _state.mode == K93PageTurnModeScroll) {
        CGFloat z = [self effectiveContinuousZoom];
        CGFloat topIns = [self activeScrollTopInset];
        CGFloat targetY = floor((CGFloat)k93_page_stage_scroll_offset_y_for_page(&_state, clamped) * z) - topIns;
        CGFloat minY = -topIns;
        CGFloat maxY = MAX(minY, self.scrollView.contentSize.height - (CGFloat)_state.viewport_height);
        targetY = MAX(minY, MIN(targetY, maxY));
        CGFloat maxX = MAX(0.0, self.scrollView.contentSize.width - (CGFloat)_state.viewport_width);
        CGFloat targetX = MAX(0.0, MIN(self.scrollView.contentOffset.x, maxX));
        [self.scrollView setContentOffset:CGPointMake(targetX, targetY) animated:YES];
        return;
    }

    _pendingAnimatedSlideCommit = NO;
    K93PageSlotDelta delta;
    k93_page_stage_go_to_page(&_state, clamped, &delta);
    [self applySlotDelta:&delta];
    [self configureScrollViewForCurrentMode];
    [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
    [self applySlotFramesToViews];
}

- (void)rebindResidentPages {
    id<K93PageStageDataSource> ds = self.dataSource;
    if (!ds) return;
    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        K93PageSlot s = _state.slots[i];
        if (!s.bound || s.page_index < 0) continue;
        id obj = self.slotViews[(NSUInteger)i];
        if ([obj isKindOfClass:[UIView class]]) {
            [ds pageStage:self bindPageView:(UIView *)obj toPageIndex:(NSInteger)s.page_index];
        }
    }
}

- (void)evictNonCurrentSlotsForMemoryWarning {
    K93PageSlotDelta delta;
    k93_page_stage_evict_non_current(&_state, &delta);
    [self applySlotDelta:&delta];
}

- (void)evictAllSlots {
    K93PageSlotDelta delta;
    k93_page_stage_evict_all(&_state, &delta);
    [self applySlotDelta:&delta];
}

- (nullable UIView *)currentPageView {
    return [self pageViewForPageIndex:(NSInteger)_state.current_page];
}

- (nullable UIView *)pageViewForPageIndex:(NSInteger)pageIndex {
    int32_t slotIdx = k93_page_stage_find_slot_for_page(&_state, (int32_t)pageIndex);
    if (slotIdx < 0 || slotIdx >= K93_PAGE_STAGE_MAX_SLOTS) return nil;
    id obj = self.slotViews[(NSUInteger)slotIdx];
    return [obj isKindOfClass:[UIView class]] ? (UIView *)obj : nil;
}

- (NSArray<UIView *> *)residentPageViews {
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithCapacity:K93_PAGE_STAGE_MAX_SLOTS];
    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        if (_state.slots[i].bound) {
            id obj = self.slotViews[(NSUInteger)i];
            if ([obj isKindOfClass:[UIView class]]) {
                [views addObject:(UIView *)obj];
            }
        }
    }
    return views;
}

- (void)applyScrollOffsetY:(CGFloat)offsetY notifyDelegate:(BOOL)notify {
    if (_state.mode != K93PageTurnModeScroll || _state.total_pages <= 0) return;
    CGFloat z = [self effectiveContinuousZoom];
    CGFloat vh = MAX(1.0, (CGFloat)_state.viewport_height);
    /* Map zoomed scroll offsetY cleanly to unzoomed viewport center for exact page recycling */
    CGFloat visCenterUnzoomed = (offsetY + vh * 0.5) / z;
    CGFloat mathOffsetY = visCenterUnzoomed - vh * 0.5;

    int32_t prevPage = _state.current_page;
    K93PageSlotDelta delta;
    int32_t newPage = k93_page_stage_update_scroll(&_state, (float)mathOffsetY, &delta);
    [self applySlotDelta:&delta];
    [self applySlotFramesToViews];
    if (notify && newPage != prevPage &&
        [self.delegate respondsToSelector:@selector(pageStage:didChangeCurrentPageIndex:)]) {
        [self.delegate pageStage:self didChangeCurrentPageIndex:(NSInteger)newPage];
    }
}

#pragma mark - 2D Paper-Slide Edge Gradient Seam (48B Texture, Zero CA Shadow)

- (void)updateEdgeGradientForSlideOffsetX:(CGFloat)offsetX {
    if (_state.mode != K93PageTurnModeSlide || _state.total_pages <= 1) {
        self.edgeGradientView.hidden = YES;
        return;
    }
    CGFloat vw = (CGFloat)_state.viewport_width;
    CGFloat vh = (CGFloat)_state.viewport_height;
    CGFloat restX = (CGFloat)k93_page_stage_slide_rest_offset_x(&_state);
    CGFloat delta = offsetX - restX;
    if (fabs(delta) < 1.0) {
        self.edgeGradientView.hidden = YES;
        return;
    }
    /* Place the 12px gradient strip along the seam trailing the left-hand page */
    CGFloat seamX = (delta > 0.0) ? (restX + vw) : restX;
    self.edgeGradientView.frame = CGRectMake(floor(seamX), 0.0, 12.0, floor(vh));
    self.edgeGradientView.hidden = NO;
    [self.scrollView bringSubviewToFront:self.edgeGradientView];
}

- (void)finalizeSlideLanding {
    if (_state.mode != K93PageTurnModeSlide || _state.total_pages <= 0) return;
    self.edgeGradientView.hidden = YES;

    int32_t prevPage = _state.current_page;
    int32_t landedPage;
    if (_pendingAnimatedSlideCommit) {
        _pendingAnimatedSlideCommit = NO;
        landedPage = (int32_t)MAX(0, MIN(_pendingAnimatedTargetPage, (NSInteger)_state.total_pages - 1));
    } else {
        landedPage = k93_page_stage_slide_page_for_offset_x(&_state, (float)self.scrollView.contentOffset.x);
    }

    if (landedPage != prevPage) {
        K93PageSlotDelta delta;
        k93_page_stage_go_to_page(&_state, landedPage, &delta);
        [self applySlotDelta:&delta];
        [self configureScrollViewForCurrentMode];
        [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
        [self applySlotFramesToViews];
        if ([self.delegate respondsToSelector:@selector(pageStage:didChangeCurrentPageIndex:)]) {
            [self.delegate pageStage:self didChangeCurrentPageIndex:(NSInteger)landedPage];
        }
    } else {
        [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
    }
}

#pragma mark - UIScrollViewDelegate

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    (void)scrollView;
    if ([self.delegate respondsToSelector:@selector(pageStageWillBeginInteractiveScroll:)]) {
        [self.delegate pageStageWillBeginInteractiveScroll:self];
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (_suppressScrollCallbacks) return;
    if (_state.mode == K93PageTurnModeSlide) {
        [self updateEdgeGradientForSlideOffsetX:scrollView.contentOffset.x];
    } else if (_state.mode == K93PageTurnModeScroll) {
        [self applyScrollOffsetY:scrollView.contentOffset.y notifyDelegate:YES];
    }
    if ([self.delegate respondsToSelector:@selector(pageStageDidScroll:)]) {
        [self.delegate pageStageDidScroll:self];
    }
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    (void)scrollView;
    if (!decelerate) {
        if (_state.mode == K93PageTurnModeSlide) {
            [self finalizeSlideLanding];
        }
        if ([self.delegate respondsToSelector:@selector(pageStageDidEndInteractiveScroll:)]) {
            [self.delegate pageStageDidEndInteractiveScroll:self];
        }
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    (void)scrollView;
    if (_state.mode == K93PageTurnModeSlide) {
        [self finalizeSlideLanding];
    }
    if ([self.delegate respondsToSelector:@selector(pageStageDidEndInteractiveScroll:)]) {
        [self.delegate pageStageDidEndInteractiveScroll:self];
    }
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    (void)scrollView;
    if (_state.mode == K93PageTurnModeSlide) {
        [self finalizeSlideLanding];
    }
}

@end
