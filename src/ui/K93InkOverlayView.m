#import "K93InkOverlayView.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

@implementation K93InkVisiblePage
@end

#pragma mark - Cached Decoded Stroke Entry

@interface K93InkCachedStroke : NSObject {
@public
    K93InkPoint *_points;
    size_t _pointCount;
    K93InkBBox _bbox;
}
@property (nonatomic, strong) K93PageDrawing *record;
- (nullable instancetype)initWithDrawing:(K93PageDrawing *)drawing;
@end

@implementation K93InkCachedStroke

- (nullable instancetype)initWithDrawing:(K93PageDrawing *)drawing {
    if (!drawing || drawing.pointsBlob.length < K93_INK_BLOB_HEADER_SIZE) {
        return nil;
    }
    size_t count = 0;
    if (k93_ink_blob_point_count((const uint8_t *)drawing.pointsBlob.bytes,
                                 (size_t)drawing.pointsBlob.length,
                                 &count) != 0 || count == 0) {
        return nil;
    }
    self = [super init];
    if (self) {
        _record = [drawing copy];
        _points = (K93InkPoint *)malloc(count * sizeof(K93InkPoint));
        if (_points == NULL) {
            return nil;
        }
        _pointCount = k93_ink_decode_blob((const uint8_t *)drawing.pointsBlob.bytes,
                                          (size_t)drawing.pointsBlob.length,
                                          _points,
                                          count);
        if (_pointCount == 0) {
            free(_points);
            _points = NULL;
            return nil;
        }
        k93_ink_compute_bbox(_points, _pointCount, &_bbox);
    }
    return self;
}

- (void)dealloc {
    free(_points);
    _points = NULL;
    _pointCount = 0;
}

@end

#pragma mark - Single-Finger Immediate Draw Recognizer (Yields to 2-Finger Pinch/Pan)

@interface K93InkDrawGestureRecognizer ()
@property (nonatomic, strong, nullable) UITouch *trackedTouch;
@property (nonatomic, assign, readwrite) CGPoint currentLocationInView;
@end

@implementation K93InkDrawGestureRecognizer

- (instancetype)initWithTarget:(nullable id)target action:(nullable SEL)action {
    self = [super initWithTarget:target action:action];
    if (self) {
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
        self.cancelsTouchesInView = NO;
    }
    return self;
}

- (void)reset {
    [super reset];
    self.trackedTouch = nil;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    NSSet<UITouch *> *allTouches = [event allTouches];
    if (allTouches.count > 1 || touches.count > 1) {
        if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) {
            self.state = UIGestureRecognizerStateCancelled;
        } else {
            self.state = UIGestureRecognizerStateFailed;
        }
        return;
    }

    UITouch *touch = [touches anyObject];
    if (!touch) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }

    if (self.excludedView && !self.excludedView.hidden && self.excludedView.alpha > 0.01) {
        CGPoint inExcluded = [touch locationInView:self.excludedView];
        if ([self.excludedView pointInside:inExcluded withEvent:event]) {
            self.state = UIGestureRecognizerStateFailed;
            return;
        }
    }

    UIView *v = touch.view;
    while (v != nil && v != self.view) {
        if ([v isKindOfClass:[UIControl class]]) {
            self.state = UIGestureRecognizerStateFailed;
            return;
        }
        v = v.superview;
    }

    self.trackedTouch = touch;
    self.currentLocationInView = [touch locationInView:self.view];
    self.state = UIGestureRecognizerStateBegan;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    if ([event allTouches].count > 1) {
        self.state = UIGestureRecognizerStateCancelled;
        return;
    }
    if (self.trackedTouch && [touches containsObject:self.trackedTouch]) {
        self.currentLocationInView = [self.trackedTouch locationInView:self.view];
        self.state = UIGestureRecognizerStateChanged;
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    if (self.trackedTouch && [touches containsObject:self.trackedTouch]) {
        self.currentLocationInView = [self.trackedTouch locationInView:self.view];
        self.state = UIGestureRecognizerStateEnded;
    } else if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateEnded;
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    self.state = UIGestureRecognizerStateCancelled;
}

@end

#pragma mark - K93InkOverlayView

static NSDictionary *k93_inkNoAnimActions(void) {
    static NSDictionary *actions = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        actions = @{
            @"path": [NSNull null],
            @"strokeColor": [NSNull null],
            @"fillColor": [NSNull null],
            @"lineWidth": [NSNull null],
            @"opacity": [NSNull null],
            @"hidden": [NSNull null],
            @"bounds": [NSNull null],
            @"position": [NSNull null],
            @"sublayers": [NSNull null]
        };
    });
    return actions;
}

static UIColor *k93_inkOpaqueColorFromARGB(uint32_t argb) {
    CGFloat r = (CGFloat)((argb >> 16) & 0xFFU) / 255.0;
    CGFloat g = (CGFloat)((argb >> 8) & 0xFFU) / 255.0;
    CGFloat b = (CGFloat)(argb & 0xFFU) / 255.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0];
}

static UIColor *k93_inkColorFromARGB(uint32_t argb) {
    CGFloat a = (CGFloat)((argb >> 24) & 0xFFU) / 255.0;
    CGFloat r = (CGFloat)((argb >> 16) & 0xFFU) / 255.0;
    CGFloat g = (CGFloat)((argb >> 8) & 0xFFU) / 255.0;
    CGFloat b = (CGFloat)(argb & 0xFFU) / 255.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}

@interface K93InkOverlayView () {
    K93InkUndoStack _undoStack;
    K93InkPoint *_rawPoints;
    size_t _rawCount;
    size_t _rawCap;
    CGMutablePathRef _livePreviewPath;
    BOOL _isTrackingStroke;
    CGPoint _lastScreenPoint;
    K93InkPoint _lastEraserNormPoint;
}
@property (nonatomic, strong) CALayer *highlighterContainerLayer;
@property (nonatomic, strong) CALayer *penContainerLayer;
@property (nonatomic, strong) CAShapeLayer *highlighterClipMaskLayer;
@property (nonatomic, strong) CAShapeLayer *penClipMaskLayer;
@property (nonatomic, strong) CAShapeLayer *livePreviewLayer;
@property (nonatomic, strong) NSMutableDictionary<NSString *, CAShapeLayer *> *bucketLayers;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSMutableArray<K93InkCachedStroke *> *> *pageStrokeCache;
@property (nonatomic, strong) NSMutableArray<K93InkCachedStroke *> *stagedErasedStrokes;
@property (nonatomic, copy) NSArray<K93InkVisiblePage *> *visiblePages;
@property (nonatomic, strong, nullable) K93InkVisiblePage *activeStrokePage;
@property (nonatomic, assign, readwrite) NSUInteger activeStyleBucketCount;
@property (nonatomic, assign, readwrite) NSUInteger highlighterBucketCount;
@property (nonatomic, assign, readwrite) NSUInteger penBucketCount;
@end

@implementation K93InkOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = NO;
        self.backgroundColor = [UIColor clearColor];
        self.clipsToBounds = YES;
        self.userInteractionEnabled = NO;
        self.contentScaleFactor = 1.0;
        self.layer.contentsScale = 1.0;

        k93_ink_undo_init(&_undoStack);
        _activeTool = K93InkToolPen;
        _activeColorARGB = 0xFF1B1B1DU;
        _activeWidthNorm = 0.0042;
        _bucketLayers = [NSMutableDictionary dictionary];
        _pageStrokeCache = [NSMutableDictionary dictionary];
        _stagedErasedStrokes = [NSMutableArray array];
        _visiblePages = @[];

        NSDictionary *noAnim = k93_inkNoAnimActions();

        _highlighterContainerLayer = [CALayer layer];
        _highlighterContainerLayer.actions = noAnim;
        _highlighterContainerLayer.contentsScale = 1.0;
        _highlighterClipMaskLayer = [CAShapeLayer layer];
        _highlighterClipMaskLayer.actions = noAnim;
        _highlighterClipMaskLayer.contentsScale = 1.0;
        _highlighterClipMaskLayer.fillColor = [UIColor blackColor].CGColor;
        _highlighterContainerLayer.mask = _highlighterClipMaskLayer;
        [self.layer addSublayer:_highlighterContainerLayer];

        _penContainerLayer = [CALayer layer];
        _penContainerLayer.actions = noAnim;
        _penContainerLayer.contentsScale = 1.0;
        _penClipMaskLayer = [CAShapeLayer layer];
        _penClipMaskLayer.actions = noAnim;
        _penClipMaskLayer.contentsScale = 1.0;
        _penClipMaskLayer.fillColor = [UIColor blackColor].CGColor;
        _penContainerLayer.mask = _penClipMaskLayer;
        [self.layer addSublayer:_penContainerLayer];

        _livePreviewLayer = [CAShapeLayer layer];
        _livePreviewLayer.actions = noAnim;
        _livePreviewLayer.fillColor = NULL;
        _livePreviewLayer.lineCap = kCALineCapRound;
        _livePreviewLayer.lineJoin = kCALineJoinRound;
        _livePreviewLayer.contentsScale = 1.0;
        _livePreviewLayer.hidden = YES;
        [self.layer addSublayer:_livePreviewLayer];
    }
    return self;
}

- (void)dealloc {
    k93_ink_undo_free(&_undoStack);
    free(_rawPoints);
    _rawPoints = NULL;
    if (_livePreviewPath != NULL) {
        CGPathRelease(_livePreviewPath);
        _livePreviewPath = NULL;
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    self.highlighterContainerLayer.frame = b;
    self.highlighterClipMaskLayer.frame = b;
    self.penContainerLayer.frame = b;
    self.penClipMaskLayer.frame = b;
    self.livePreviewLayer.frame = b;
    for (CAShapeLayer *layer in self.bucketLayers.allValues) {
        layer.frame = b;
    }
}

- (K93Database *)activeDatabase {
    return self.database ?: [K93Database sharedDatabase];
}

- (BOOL)canUndo {
    return (k93_ink_undo_can_undo(&_undoStack) != 0);
}

- (BOOL)canRedo {
    return (k93_ink_undo_can_redo(&_undoStack) != 0);
}

- (void)setBookId:(int64_t)bookId {
    if (_bookId != bookId) {
        _bookId = bookId;
        [self cancelActiveStroke];
        k93_ink_undo_clear(&_undoStack);
        [self.pageStrokeCache removeAllObjects];
        [self reloadVisiblePagesFromDatabase];
    }
}

#pragma mark - Visible Pages & SQLite Cache (Strictly Bounded to Resident Pages)

- (NSMutableArray<K93InkCachedStroke *> *)ensureStrokesLoadedForPageIndex:(NSInteger)pageIndex {
    if (pageIndex < 0 || self.bookId <= 0) {
        return [NSMutableArray array];
    }
    NSNumber *key = @(pageIndex);
    NSMutableArray<K93InkCachedStroke *> *cached = self.pageStrokeCache[key];
    if (cached != nil) {
        return cached;
    }
    NSArray<K93PageDrawing *> *rows = [[self activeDatabase] drawingsForBookId:self.bookId pageIndex:pageIndex];
    NSMutableArray<K93InkCachedStroke *> *decoded = [NSMutableArray arrayWithCapacity:rows.count];
    for (K93PageDrawing *row in rows) {
        K93InkCachedStroke *cs = [[K93InkCachedStroke alloc] initWithDrawing:row];
        if (cs) {
            [decoded addObject:cs];
        }
    }
    self.pageStrokeCache[key] = decoded;
    return decoded;
}

- (void)pruneOffscreenPageCachesForce:(BOOL)force {
    if (!force && self.pageStrokeCache.count <= 3) return;
    NSMutableSet<NSNumber *> *keep = [NSMutableSet setWithCapacity:self.visiblePages.count];
    for (K93InkVisiblePage *vp in self.visiblePages) {
        [keep addObject:@(vp.pageIndex)];
    }
    NSArray<NSNumber *> *keys = [self.pageStrokeCache.allKeys copy];
    for (NSNumber *k in keys) {
        if (![keep containsObject:k]) {
            [self.pageStrokeCache removeObjectForKey:k];
        }
    }
}

- (void)updateVisiblePages:(NSArray<K93InkVisiblePage *> *)visiblePages {
    self.visiblePages = visiblePages ? [visiblePages copy] : @[];
    for (K93InkVisiblePage *vp in self.visiblePages) {
        [self ensureStrokesLoadedForPageIndex:vp.pageIndex];
    }
    [self pruneOffscreenPageCachesForce:NO];
    [self rebuildStyleBucketLayers];
}

- (void)reloadVisiblePagesFromDatabase {
    [self cancelActiveStroke];
    [self.pageStrokeCache removeAllObjects];
    for (K93InkVisiblePage *vp in self.visiblePages) {
        [self ensureStrokesLoadedForPageIndex:vp.pageIndex];
    }
    [self rebuildStyleBucketLayers];
}

- (NSUInteger)strokeCountForPageIndex:(NSInteger)pageIndex {
    if (pageIndex < 0 || self.bookId <= 0) return 0;
    return [self ensureStrokesLoadedForPageIndex:pageIndex].count;
}

- (void)handleMemoryWarning {
    [self pruneOffscreenPageCachesForce:YES];
    if (!_isTrackingStroke && _rawPoints != NULL) {
        free(_rawPoints);
        _rawPoints = NULL;
        _rawCount = 0;
        _rawCap = 0;
    }
}

#pragma mark - Style-Bucketed CAShapeLayer Projection (1x..8x Zoom-Invariant)

- (void)rebuildStyleBucketLayers {
    CGRect bounds = self.bounds;
    if (CGRectIsEmpty(bounds) || self.visiblePages.count == 0) {
        for (CAShapeLayer *layer in self.bucketLayers.allValues) {
            layer.path = NULL;
            layer.hidden = YES;
        }
        self.highlighterClipMaskLayer.path = NULL;
        self.penClipMaskLayer.path = NULL;
        self.activeStyleBucketCount = 0;
        self.highlighterBucketCount = 0;
        self.penBucketCount = 0;
        return;
    }

    NSMutableDictionary<NSString *, NSValue *> *bucketPaths = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSDictionary *> *bucketMeta = [NSMutableDictionary dictionary];
    CGMutablePathRef clipMaskPath = CGPathCreateMutable();

    for (K93InkVisiblePage *vp in self.visiblePages) {
        CGRect fullRect = vp.fullPageRectInOverlay;
        CGRect pageRect = CGRectIsEmpty(vp.pageRectInOverlay) ? fullRect : vp.pageRectInOverlay;
        if (fullRect.size.width <= 1.0 || fullRect.size.height <= 1.0) continue;

        CGRect visClip = CGRectIntersection(bounds, pageRect);
        if (CGRectIsEmpty(visClip)) continue;
        if (clipMaskPath != NULL) {
            CGPathAddRect(clipMaskPath, NULL, visClip);
        }

        K93InkBBox visNorm;
        visNorm.min_x = (float)((CGRectGetMinX(visClip) - fullRect.origin.x) / fullRect.size.width);
        visNorm.min_y = (float)((CGRectGetMinY(visClip) - fullRect.origin.y) / fullRect.size.height);
        visNorm.max_x = (float)((CGRectGetMaxX(visClip) - fullRect.origin.x) / fullRect.size.width);
        visNorm.max_y = (float)((CGRectGetMaxY(visClip) - fullRect.origin.y) / fullRect.size.height);

        NSArray<K93InkCachedStroke *> *strokes = [self ensureStrokesLoadedForPageIndex:vp.pageIndex];
        for (K93InkCachedStroke *cs in strokes) {
            if (cs->_points == NULL || cs->_pointCount == 0) continue;
            float pad = (float)cs.record.widthNorm * 2.5f + 0.01f;
            if (!k93_ink_bbox_intersects(cs->_bbox, visNorm, pad)) {
                continue;
            }

            CGFloat lineWidthPt = MAX(1.0, cs.record.widthNorm * fullRect.size.width);
            NSInteger quantHalfPx = MAX(2, (NSInteger)llround(lineWidthPt * 2.0));
            CGFloat snappedLineW = (CGFloat)quantHalfPx * 0.5;
            K93InkToolType tool = (cs.record.tool == K93InkToolHighlighter) ? K93InkToolHighlighter : K93InkToolPen;
            uint32_t argb = cs.record.colorARGB;

            NSString *bucketKey = [NSString stringWithFormat:@"%d_%08X_%ld",
                                   (int)tool, (unsigned)argb, (long)quantHalfPx];

            CGMutablePathRef path = NULL;
            NSValue *existingVal = bucketPaths[bucketKey];
            if (existingVal != nil) {
                path = (CGMutablePathRef)[existingVal pointerValue];
            } else {
                path = CGPathCreateMutable();
                bucketPaths[bucketKey] = [NSValue valueWithPointer:path];
                bucketMeta[bucketKey] = @{
                    @"tool": @((NSInteger)tool),
                    @"argb": @((unsigned long long)argb),
                    @"width": @(snappedLineW)
                };
            }

            CGFloat ox = fullRect.origin.x;
            CGFloat oy = fullRect.origin.y;
            CGFloat fw = fullRect.size.width;
            CGFloat fh = fullRect.size.height;

            CGFloat x0 = ox + (CGFloat)cs->_points[0].x * fw;
            CGFloat y0 = oy + (CGFloat)cs->_points[0].y * fh;
            CGPathMoveToPoint(path, NULL, x0, y0);
            if (cs->_pointCount == 1) {
                CGPathAddLineToPoint(path, NULL, x0 + 0.5, y0);
            } else {
                for (size_t i = 1; i < cs->_pointCount; i++) {
                    CGFloat xi = ox + (CGFloat)cs->_points[i].x * fw;
                    CGFloat yi = oy + (CGFloat)cs->_points[i].y * fh;
                    CGPathAddLineToPoint(path, NULL, xi, yi);
                }
            }
        }
    }

    /* Update/create active CAShapeLayers per style bucket */
    NSMutableSet<NSString *> *activeKeys = [NSMutableSet setWithArray:bucketPaths.allKeys];
    NSUInteger hlCount = 0;
    NSUInteger penCount = 0;

    for (NSString *key in bucketPaths) {
        CGMutablePathRef path = (CGMutablePathRef)[bucketPaths[key] pointerValue];
        NSDictionary *meta = bucketMeta[key];
        K93InkToolType tool = (K93InkToolType)[meta[@"tool"] integerValue];
        uint32_t argb = (uint32_t)[meta[@"argb"] unsignedLongLongValue];
        CGFloat lineW = (CGFloat)[meta[@"width"] doubleValue];

        CAShapeLayer *layer = self.bucketLayers[key];
        if (!layer) {
            layer = [CAShapeLayer layer];
            layer.actions = k93_inkNoAnimActions();
            layer.fillColor = NULL;
            layer.lineCap = kCALineCapRound;
            layer.lineJoin = kCALineJoinRound;
            layer.contentsScale = 1.0;
            self.bucketLayers[key] = layer;
        }

        CALayer *targetParent = (tool == K93InkToolHighlighter)
            ? self.highlighterContainerLayer : self.penContainerLayer;
        if (layer.superlayer != targetParent) {
            [layer removeFromSuperlayer];
            [targetParent addSublayer:layer];
        }

        layer.frame = bounds;
        layer.lineWidth = lineW;
        if (tool == K93InkToolHighlighter) {
            /* Uniform group opacity = 0.32 with opaque strokeColor -> zero double-darkening! */
            layer.strokeColor = k93_inkOpaqueColorFromARGB(argb).CGColor;
            layer.opacity = K93_INK_HIGHLIGHTER_OPACITY;
            hlCount++;
        } else {
            layer.strokeColor = k93_inkColorFromARGB(argb).CGColor;
            layer.opacity = 1.0f;
            penCount++;
        }
        layer.hidden = NO;
        layer.path = path;
        CGPathRelease(path);
    }

    /* Remove unused style buckets so layer count stays minimal */
    NSArray<NSString *> *existingKeys = [self.bucketLayers.allKeys copy];
    for (NSString *k in existingKeys) {
        if (![activeKeys containsObject:k]) {
            CAShapeLayer *stale = self.bucketLayers[k];
            stale.path = NULL;
            [stale removeFromSuperlayer];
            [self.bucketLayers removeObjectForKey:k];
        }
    }

    self.highlighterClipMaskLayer.frame = bounds;
    self.highlighterClipMaskLayer.path = clipMaskPath;
    self.penClipMaskLayer.frame = bounds;
    self.penClipMaskLayer.path = clipMaskPath;
    if (clipMaskPath != NULL) {
        CGPathRelease(clipMaskPath);
    }

    self.highlighterBucketCount = hlCount;
    self.penBucketCount = penCount;
    self.activeStyleBucketCount = hlCount + penCount;
}

#pragma mark - Live Stroke Drawing & Eraser Hit-Testing

- (nullable K93InkVisiblePage *)visiblePageAtOverlayPoint:(CGPoint)point {
    for (K93InkVisiblePage *vp in self.visiblePages) {
        CGRect hitRect = CGRectIsEmpty(vp.pageRectInOverlay) ? vp.fullPageRectInOverlay : vp.pageRectInOverlay;
        if (CGRectContainsPoint(hitRect, point)) {
            return vp;
        }
    }
    return nil;
}

- (K93InkPoint)normalizedPointForOverlayPoint:(CGPoint)point onPage:(K93InkVisiblePage *)page {
    CGRect full = page.fullPageRectInOverlay;
    float nx = (full.size.width > 1.0) ? (float)((point.x - full.origin.x) / full.size.width) : 0.0f;
    float ny = (full.size.height > 1.0) ? (float)((point.y - full.origin.y) / full.size.height) : 0.0f;
    if (nx < 0.0f) nx = 0.0f;
    if (nx > 1.0f) nx = 1.0f;
    if (ny < 0.0f) ny = 0.0f;
    if (ny > 1.0f) ny = 1.0f;
    K93InkPoint p = { nx, ny };
    return p;
}

- (void)appendRawNormPoint:(K93InkPoint)pt {
    if (_rawCount >= K93_INK_MAX_POINTS) return;
    if (_rawCount >= _rawCap) {
        size_t newCap = (_rawCap == 0) ? 256U : (_rawCap * 2U);
        if (newCap > K93_INK_MAX_POINTS) newCap = K93_INK_MAX_POINTS;
        K93InkPoint *grown = (K93InkPoint *)realloc(_rawPoints, newCap * sizeof(K93InkPoint));
        if (grown == NULL) return;
        _rawPoints = grown;
        _rawCap = newCap;
    }
    _rawPoints[_rawCount++] = pt;
}

- (CGPoint)clampedOverlayPoint:(CGPoint)point forPage:(K93InkVisiblePage *)page {
    CGRect clip = CGRectIsEmpty(page.pageRectInOverlay) ? page.fullPageRectInOverlay : page.pageRectInOverlay;
    if (CGRectIsEmpty(clip)) return point;
    CGFloat cx = MAX(CGRectGetMinX(clip), MIN(CGRectGetMaxX(clip), point.x));
    CGFloat cy = MAX(CGRectGetMinY(clip), MIN(CGRectGetMaxY(clip), point.y));
    return CGPointMake(cx, cy);
}

- (void)stageEraseStrokesAlongSegmentFrom:(K93InkPoint)normA
                                       to:(K93InkPoint)normB
                                   onPage:(K93InkVisiblePage *)page {
    if (!page || self.bookId <= 0) return;
    NSMutableArray<K93InkCachedStroke *> *strokes = [self ensureStrokesLoadedForPageIndex:page.pageIndex];
    if (strokes.count == 0) return;

    CGFloat fullW = MAX(100.0, page.fullPageRectInOverlay.size.width);
    float baseRadius = (float)(14.0 / fullW);
    if (baseRadius < 0.004f) baseRadius = 0.004f;
    if (baseRadius > 0.05f) baseRadius = 0.05f;

    NSMutableIndexSet *toRemove = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < strokes.count; i++) {
        K93InkCachedStroke *cs = strokes[i];
        float hitRadius = fmaxf(baseRadius, (float)cs.record.widthNorm * 0.65f);
        if (k93_ink_hit_test_segment(cs->_points, cs->_pointCount, &cs->_bbox, normA, normB, hitRadius)) {
            [self.stagedErasedStrokes addObject:cs];
            [toRemove addIndex:i];
        }
    }

    if (toRemove.count > 0) {
        [strokes removeObjectsAtIndexes:toRemove];
        [self rebuildStyleBucketLayers];
    }
}

- (void)commitStagedErasedStrokes {
    if (self.stagedErasedStrokes.count == 0) return;
    K93Database *db = [self activeDatabase];
    for (K93InkCachedStroke *cs in self.stagedErasedStrokes) {
        K93InkStrokeData snap;
        if ([cs.record fillCStrokeData:&snap]) {
            k93_ink_undo_push_delete(&_undoStack, &snap);
            k93_ink_stroke_free_members(&snap);
        }
        [db deleteDrawingWithId:cs.record.drawingId];
    }
    [self.stagedErasedStrokes removeAllObjects];
    [self rebuildStyleBucketLayers];
    if ([self.delegate respondsToSelector:@selector(inkOverlayViewDidChangeStrokes:)]) {
        [self.delegate inkOverlayViewDidChangeStrokes:self];
    }
}

- (void)restoreStagedErasedStrokes {
    if (self.stagedErasedStrokes.count == 0) return;
    for (K93InkCachedStroke *cs in self.stagedErasedStrokes) {
        if (!cs.record) continue;
        NSNumber *key = @(cs.record.pageIndex);
        NSMutableArray<K93InkCachedStroke *> *list = self.pageStrokeCache[key];
        if (!list) continue;
        BOOL exists = NO;
        for (K93InkCachedStroke *item in list) {
            if (item.record.drawingId == cs.record.drawingId) {
                exists = YES;
                break;
            }
        }
        if (!exists) {
            [list addObject:cs];
        }
    }
    [self.stagedErasedStrokes removeAllObjects];
    [self rebuildStyleBucketLayers];
}

- (void)beginStrokeAtOverlayPoint:(CGPoint)point {
    if (!self.inkModeActive || self.bookId <= 0) return;
    [self cancelActiveStroke];

    K93InkVisiblePage *page = [self visiblePageAtOverlayPoint:point];
    if (!page) return;

    CGPoint clampedPt = [self clampedOverlayPoint:point forPage:page];
    self.activeStrokePage = page;
    _isTrackingStroke = YES;
    _lastScreenPoint = clampedPt;
    _rawCount = 0;

    if ([self.delegate respondsToSelector:@selector(inkOverlayViewDidBeginActiveStroke:)]) {
        [self.delegate inkOverlayViewDidBeginActiveStroke:self];
    }

    K93InkPoint normPt = [self normalizedPointForOverlayPoint:clampedPt onPage:page];

    if (_livePreviewPath != NULL) {
        CGPathRelease(_livePreviewPath);
    }
    _livePreviewPath = CGPathCreateMutable();
    CGPathMoveToPoint(_livePreviewPath, NULL, clampedPt.x, clampedPt.y);
    CGPathAddLineToPoint(_livePreviewPath, NULL, clampedPt.x + 0.5, clampedPt.y);

    if (self.activeTool == K93InkToolEraser) {
        /* Defer deletion until drag/touch-up so a 2-finger pinch/pan never deletes strokes. */
        _lastEraserNormPoint = normPt;
        self.livePreviewLayer.strokeColor = [UIColor colorWithRed:0.85 green:0.25 blue:0.25 alpha:0.55].CGColor;
        self.livePreviewLayer.opacity = 1.0f;
        self.livePreviewLayer.lineWidth = 3.0;
        self.livePreviewLayer.lineDashPattern = @[ @4, @4 ];
        self.livePreviewLayer.path = _livePreviewPath;
        self.livePreviewLayer.hidden = NO;
    } else {
        [self appendRawNormPoint:normPt];
        CGFloat lineW = MAX(1.0, self.activeWidthNorm * page.fullPageRectInOverlay.size.width);
        self.livePreviewLayer.lineDashPattern = nil;
        self.livePreviewLayer.lineWidth = lineW;
        if (self.activeTool == K93InkToolHighlighter) {
            self.livePreviewLayer.strokeColor = k93_inkOpaqueColorFromARGB(self.activeColorARGB).CGColor;
            self.livePreviewLayer.opacity = K93_INK_HIGHLIGHTER_OPACITY;
        } else {
            self.livePreviewLayer.strokeColor = k93_inkColorFromARGB(self.activeColorARGB).CGColor;
            self.livePreviewLayer.opacity = 1.0f;
        }
        self.livePreviewLayer.path = _livePreviewPath;
        self.livePreviewLayer.hidden = NO;
    }
}

- (void)continueStrokeAtOverlayPoint:(CGPoint)point {
    if (!_isTrackingStroke || !self.activeStrokePage) return;

    CGPoint clampedPt = [self clampedOverlayPoint:point forPage:self.activeStrokePage];
    CGFloat dx = clampedPt.x - _lastScreenPoint.x;
    CGFloat dy = clampedPt.y - _lastScreenPoint.y;
    if (dx * dx + dy * dy < 2.25) {
        return; /* 1.5 px jitter filter */
    }
    _lastScreenPoint = clampedPt;

    K93InkPoint normPt = [self normalizedPointForOverlayPoint:clampedPt onPage:self.activeStrokePage];
    if (_livePreviewPath != NULL) {
        CGPathAddLineToPoint(_livePreviewPath, NULL, clampedPt.x, clampedPt.y);
        self.livePreviewLayer.path = _livePreviewPath;
    }

    if (self.activeTool == K93InkToolEraser) {
        [self stageEraseStrokesAlongSegmentFrom:_lastEraserNormPoint to:normPt onPage:self.activeStrokePage];
        _lastEraserNormPoint = normPt;
    } else {
        [self appendRawNormPoint:normPt];
    }
}

- (void)endStrokeAtOverlayPoint:(CGPoint)point {
    if (!_isTrackingStroke || !self.activeStrokePage) {
        [self cancelActiveStroke];
        return;
    }

    K93InkVisiblePage *page = self.activeStrokePage;
    CGPoint clampedPt = [self clampedOverlayPoint:point forPage:page];
    K93InkPoint normPt = [self normalizedPointForOverlayPoint:clampedPt onPage:page];

    if (self.activeTool == K93InkToolEraser) {
        [self stageEraseStrokesAlongSegmentFrom:_lastEraserNormPoint to:normPt onPage:page];
        [self commitStagedErasedStrokes];
        [self finishActiveStrokeCleanup];
        return;
    }

    if (_rawCount == 0 ||
        fabsf(normPt.x - _rawPoints[_rawCount - 1].x) > 1e-5f ||
        fabsf(normPt.y - _rawPoints[_rawCount - 1].y) > 1e-5f) {
        [self appendRawNormPoint:normPt];
    }

    if (_rawCount > 0) {
        float eps = k93_ink_adaptive_epsilon((float)page.basePageWidth, (float)page.zoomScale);
        K93InkPoint *simplified = (K93InkPoint *)malloc(_rawCount * sizeof(K93InkPoint));
        if (simplified != NULL) {
            size_t simpCount = k93_ink_rdp_simplify(_rawPoints, _rawCount, eps, simplified, _rawCount);
            if (simpCount > 0) {
                K93InkBBox bbox;
                k93_ink_compute_bbox(simplified, simpCount, &bbox);
                size_t blobSize = k93_ink_blob_size_for_points(simpCount);
                uint8_t *blobBuf = (blobSize > 0) ? (uint8_t *)malloc(blobSize) : NULL;
                if (blobBuf != NULL) {
                    size_t written = k93_ink_encode_blob(simplified, simpCount, blobBuf, blobSize);
                    if (written == blobSize) {
                        K93PageDrawing *d = [[K93PageDrawing alloc] init];
                        d.bookId = self.bookId;
                        d.pageIndex = page.pageIndex;
                        d.tool = (self.activeTool == K93InkToolHighlighter)
                            ? K93InkToolHighlighter : K93InkToolPen;
                        d.colorARGB = self.activeColorARGB;
                        d.widthNorm = self.activeWidthNorm;
                        d.bboxMinX = bbox.min_x;
                        d.bboxMinY = bbox.min_y;
                        d.bboxMaxX = bbox.max_x;
                        d.bboxMaxY = bbox.max_y;
                        d.pointsBlob = [NSData dataWithBytes:blobBuf length:written];

                        K93PageDrawing *saved = [[self activeDatabase] insertDrawing:d];
                        if (saved) {
                            K93InkStrokeData undoSnap;
                            if ([saved fillCStrokeData:&undoSnap]) {
                                k93_ink_undo_push_add(&_undoStack, &undoSnap);
                                k93_ink_stroke_free_members(&undoSnap);
                            }
                            K93InkCachedStroke *cs = [[K93InkCachedStroke alloc] initWithDrawing:saved];
                            if (cs) {
                                NSMutableArray<K93InkCachedStroke *> *list = [self ensureStrokesLoadedForPageIndex:page.pageIndex];
                                [list addObject:cs];
                            }
                            [self rebuildStyleBucketLayers];
                            if ([self.delegate respondsToSelector:@selector(inkOverlayViewDidChangeStrokes:)]) {
                                [self.delegate inkOverlayViewDidChangeStrokes:self];
                            }
                        }
                    }
                    free(blobBuf);
                }
            }
            free(simplified);
        }
    }

    [self finishActiveStrokeCleanup];
}

- (void)finishActiveStrokeCleanup {
    _isTrackingStroke = NO;
    self.activeStrokePage = nil;
    _rawCount = 0;
    self.livePreviewLayer.path = NULL;
    self.livePreviewLayer.hidden = YES;
    if (_livePreviewPath != NULL) {
        CGPathRelease(_livePreviewPath);
        _livePreviewPath = NULL;
    }
    if ([self.delegate respondsToSelector:@selector(inkOverlayViewDidEndActiveStroke:)]) {
        [self.delegate inkOverlayViewDidEndActiveStroke:self];
    }
}

- (void)cancelActiveStroke {
    if (!_isTrackingStroke && _livePreviewPath == NULL && self.stagedErasedStrokes.count == 0) return;
    [self restoreStagedErasedStrokes];
    [self finishActiveStrokeCleanup];
}

- (void)handleDrawGesture:(K93InkDrawGestureRecognizer *)recognizer {
    if (!self.inkModeActive) return;
    CGPoint ptInOverlay = [recognizer.view convertPoint:recognizer.currentLocationInView toView:self];
    switch (recognizer.state) {
        case UIGestureRecognizerStateBegan:
            [self beginStrokeAtOverlayPoint:ptInOverlay];
            break;
        case UIGestureRecognizerStateChanged:
            [self continueStrokeAtOverlayPoint:ptInOverlay];
            break;
        case UIGestureRecognizerStateEnded:
            [self endStrokeAtOverlayPoint:ptInOverlay];
            break;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            [self cancelActiveStroke];
            break;
        default:
            break;
    }
}

#pragma mark - Undo / Redo / Clear Page

- (void)removeStrokeId:(int64_t)drawingId fromCachedPage:(NSInteger)pageIndex {
    NSMutableArray<K93InkCachedStroke *> *list = self.pageStrokeCache[@(pageIndex)];
    if (!list) return;
    for (NSUInteger i = 0; i < list.count; i++) {
        if (list[i].record.drawingId == drawingId) {
            [list removeObjectAtIndex:i];
            break;
        }
    }
}

- (void)addDrawingToCachedPage:(K93PageDrawing *)drawing {
    if (!drawing) return;
    NSNumber *key = @(drawing.pageIndex);
    NSMutableArray<K93InkCachedStroke *> *list = self.pageStrokeCache[key];
    if (!list) {
        list = [self ensureStrokesLoadedForPageIndex:drawing.pageIndex];
        /* ensureStrokesLoadedForPageIndex already queried DB including the inserted row */
        BOOL alreadyPresent = NO;
        for (K93InkCachedStroke *cs in list) {
            if (cs.record.drawingId == drawing.drawingId) {
                alreadyPresent = YES;
                break;
            }
        }
        if (alreadyPresent) return;
    }
    K93InkCachedStroke *cs = [[K93InkCachedStroke alloc] initWithDrawing:drawing];
    if (cs) {
        [list addObject:cs];
    }
}

- (BOOL)performUndo {
    [self cancelActiveStroke];
    K93InkUndoCommand *cmd = k93_ink_undo_step_undo(&_undoStack);
    if (cmd == NULL) return NO;

    K93Database *db = [self activeDatabase];
    if (cmd->type == K93InkUndoCmdAddStroke) {
        for (size_t i = 0; i < cmd->stroke_count; i++) {
            [db deleteDrawingWithId:cmd->strokes[i].id];
            [self removeStrokeId:cmd->strokes[i].id fromCachedPage:(NSInteger)cmd->strokes[i].page_index];
        }
    } else if (cmd->type == K93InkUndoCmdDeleteStroke || cmd->type == K93InkUndoCmdClearPage) {
        for (size_t i = 0; i < cmd->stroke_count; i++) {
            K93PageDrawing *d = [K93PageDrawing drawingFromCStrokeData:&cmd->strokes[i]];
            K93PageDrawing *inserted = [db insertDrawing:d];
            if (inserted) {
                cmd->strokes[i].id = inserted.drawingId;
                [self addDrawingToCachedPage:inserted];
            }
        }
    }

    [self rebuildStyleBucketLayers];
    if ([self.delegate respondsToSelector:@selector(inkOverlayViewDidChangeStrokes:)]) {
        [self.delegate inkOverlayViewDidChangeStrokes:self];
    }
    return YES;
}

- (BOOL)performRedo {
    [self cancelActiveStroke];
    K93InkUndoCommand *cmd = k93_ink_undo_step_redo(&_undoStack);
    if (cmd == NULL) return NO;

    K93Database *db = [self activeDatabase];
    if (cmd->type == K93InkUndoCmdAddStroke) {
        for (size_t i = 0; i < cmd->stroke_count; i++) {
            K93PageDrawing *d = [K93PageDrawing drawingFromCStrokeData:&cmd->strokes[i]];
            K93PageDrawing *inserted = [db insertDrawing:d];
            if (inserted) {
                cmd->strokes[i].id = inserted.drawingId;
                [self addDrawingToCachedPage:inserted];
            }
        }
    } else if (cmd->type == K93InkUndoCmdDeleteStroke || cmd->type == K93InkUndoCmdClearPage) {
        for (size_t i = 0; i < cmd->stroke_count; i++) {
            [db deleteDrawingWithId:cmd->strokes[i].id];
            [self removeStrokeId:cmd->strokes[i].id fromCachedPage:(NSInteger)cmd->strokes[i].page_index];
        }
    }

    [self rebuildStyleBucketLayers];
    if ([self.delegate respondsToSelector:@selector(inkOverlayViewDidChangeStrokes:)]) {
        [self.delegate inkOverlayViewDidChangeStrokes:self];
    }
    return YES;
}

- (BOOL)clearStrokesOnPageIndex:(NSInteger)pageIndex {
    if (self.bookId <= 0 || pageIndex < 0) return NO;
    [self cancelActiveStroke];

    K93Database *db = [self activeDatabase];
    NSArray<K93PageDrawing *> *existing = [db drawingsForBookId:self.bookId pageIndex:pageIndex];
    if (existing.count == 0) return NO;

    K93InkStrokeData *snaps = (K93InkStrokeData *)calloc(existing.count, sizeof(K93InkStrokeData));
    if (snaps != NULL) {
        size_t validCount = 0;
        for (K93PageDrawing *d in existing) {
            if ([d fillCStrokeData:&snaps[validCount]]) {
                validCount++;
            }
        }
        if (validCount > 0) {
            k93_ink_undo_push_clear_page(&_undoStack, self.bookId, (int32_t)pageIndex, snaps, validCount);
        }
        for (size_t i = 0; i < validCount; i++) {
            k93_ink_stroke_free_members(&snaps[i]);
        }
        free(snaps);
    }

    [db clearDrawingsForBookId:self.bookId pageIndex:pageIndex];
    self.pageStrokeCache[@(pageIndex)] = [NSMutableArray array];
    [self rebuildStyleBucketLayers];
    if ([self.delegate respondsToSelector:@selector(inkOverlayViewDidChangeStrokes:)]) {
        [self.delegate inkOverlayViewDidChangeStrokes:self];
    }
    return YES;
}

@end
