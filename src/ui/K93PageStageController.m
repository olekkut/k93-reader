#import "K93PageStageController.h"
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

@interface K93PageStageController () {
    K93PageStageState _state;
    BOOL _suppressScrollCallbacks;
    BOOL _pendingAnimatedSlideCommit;
    NSInteger _pendingAnimatedTargetPage;
}
@property (nonatomic, strong, readwrite) UIView *stageView;
@property (nonatomic, strong, readwrite) UIScrollView *scrollView;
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

        [self configureScrollViewForCurrentMode];
    }
    return self;
}

- (void)dealloc {
    _scrollView.delegate = nil;
    [self evictAllSlots];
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
    K93PageSlotDelta delta;
    k93_page_stage_set_mode(&_state, norm, &delta);
    [self applySlotDelta:&delta];
    [self configureScrollViewForCurrentMode];
    [self syncScrollViewContentGeometryAndOffsetForCurrentPage];
    [self applySlotFramesToViews];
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
    self.scrollView.indicatorStyle = theme.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleBlack;
    self.edgeGradientView.image = k93_paperEdgeGradientStrip(theme.isDark);
}

- (void)layoutInFrame:(CGRect)frame {
    CGRect snapped = CGRectMake(floor(frame.origin.x),
                                floor(frame.origin.y),
                                MAX(1.0, floor(frame.size.width)),
                                MAX(1.0, floor(frame.size.height)));
    BOOL sizeChanged = !CGSizeEqualToSize(self.stageView.bounds.size, snapped.size);
    self.stageView.frame = snapped;
    self.scrollView.frame = self.stageView.bounds;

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
        self.edgeGradientView.hidden = YES;
    } else if (_state.mode == K93PageTurnModeSlide) {
        self.scrollView.scrollEnabled = self.interactiveScrollEnabled && (_state.total_pages > 1);
        self.scrollView.pagingEnabled = YES;
        self.scrollView.alwaysBounceHorizontal = (_state.total_pages > 1);
        self.scrollView.alwaysBounceVertical = NO;
        self.scrollView.showsHorizontalScrollIndicator = NO;
        self.scrollView.showsVerticalScrollIndicator = NO;
    } else {
        self.scrollView.scrollEnabled = self.interactiveScrollEnabled && (_state.total_pages > 0);
        self.scrollView.pagingEnabled = NO;
        self.scrollView.alwaysBounceHorizontal = NO;
        self.scrollView.alwaysBounceVertical = YES;
        self.scrollView.showsHorizontalScrollIndicator = NO;
        self.scrollView.showsVerticalScrollIndicator = YES;
        self.edgeGradientView.hidden = YES;
    }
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
        CGFloat ch = MAX(vh, (CGFloat)k93_page_stage_scroll_content_height(&_state));
        CGFloat targetY = (CGFloat)k93_page_stage_scroll_offset_y_for_page(&_state, _state.current_page);
        CGFloat maxY = MAX(0.0, ch - vh);
        targetY = MAX(0.0, MIN(targetY, maxY));
        self.scrollView.contentSize = CGSizeMake(vw, ch);
        self.scrollView.contentOffset = CGPointMake(0.0, targetY);
    }
    _suppressScrollCallbacks = NO;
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
        view.frame = CGRectMake(floor((CGFloat)s.origin_x),
                                floor((CGFloat)s.origin_y),
                                floor((CGFloat)s.width),
                                floor((CGFloat)s.height));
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
            view.frame = CGRectMake(floor((CGFloat)s.origin_x),
                                    floor((CGFloat)s.origin_y),
                                    floor((CGFloat)s.width),
                                    floor((CGFloat)s.height));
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
        CGFloat targetY = (CGFloat)k93_page_stage_scroll_offset_y_for_page(&_state, clamped);
        CGFloat maxY = MAX(0.0, self.scrollView.contentSize.height - (CGFloat)_state.viewport_height);
        targetY = MAX(0.0, MIN(targetY, maxY));
        [self.scrollView setContentOffset:CGPointMake(0.0, targetY) animated:YES];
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
    int32_t prevPage = _state.current_page;
    K93PageSlotDelta delta;
    int32_t newPage = k93_page_stage_update_scroll(&_state, (float)offsetY, &delta);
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
