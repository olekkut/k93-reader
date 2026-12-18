#import "K93TiledDjVuView.h"
#import "K93TiledPDFView.h"
#import "K93ReaderTelemetry.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

@interface K93TiledDjVuView () {
    NSLock *_stateLock;
    K93DjVuDocument *_document;
    NSInteger _pageIndex;
    CGRect _cropRect;
    CGRect _renderBounds;
    K93ScanEnhanceConfig _enhanceConfig;
    uint64_t _generation;
    BOOL _invalidated;
}
@end

@implementation K93TiledDjVuView

+ (Class)layerClass {
    return [K93FastTiledLayer class];
}

- (void)commonInit {
    _stateLock = [[NSLock alloc] init];
    _pageIndex = -1;
    _cropRect = CGRectZero;
    _renderBounds = self.bounds;
    _enhanceConfig = K93ScanEnhanceConfigDefault(K93ThemeModeDay);
    _generation = 1;
    _invalidated = NO;

    self.opaque = NO;
    self.backgroundColor = [UIColor clearColor];
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;

    CGFloat scale = [UIScreen mainScreen].scale;
    if (scale < 1.0) {
        scale = 1.0;
    }

    K93FastTiledLayer *tiledLayer = (K93FastTiledLayer *)self.layer;
    tiledLayer.levelsOfDetail = 4;
    tiledLayer.levelsOfDetailBias = 3;
    tiledLayer.tileSize = CGSizeMake(256.0f, 256.0f);
    tiledLayer.contentsScale = scale;
    self.contentScaleFactor = scale;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self commonInit];
    }
    return self;
}

- (instancetype)initWithFrame:(CGRect)frame
                     document:(K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme {
    return [self initWithFrame:frame
                      document:document
                     pageIndex:pageIndex
                      cropRect:cropRect
                 enhanceConfig:K93ScanEnhanceConfigDefault(theme)];
}

- (instancetype)initWithFrame:(CGRect)frame
                     document:(K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig {
    self = [super initWithFrame:frame];
    if (self) {
        [self commonInit];
        [self configureWithDocument:document pageIndex:pageIndex cropRect:cropRect enhanceConfig:enhanceConfig];
    }
    return self;
}

- (void)dealloc {
    [_stateLock lock];
    _invalidated = YES;
    _generation++;
    _document = nil;
    _pageIndex = -1;
    _cropRect = CGRectZero;
    [_stateLock unlock];

    if (self.layer.delegate == self) {
        self.layer.delegate = nil;
    }
}

- (K93DjVuDocument *)djvuDocument {
    [_stateLock lock];
    K93DjVuDocument *doc = _document;
    [_stateLock unlock];
    return doc;
}

- (NSInteger)pageIndex {
    [_stateLock lock];
    NSInteger idx = _pageIndex;
    [_stateLock unlock];
    return idx;
}

- (CGRect)cropRect {
    [_stateLock lock];
    CGRect r = _cropRect;
    [_stateLock unlock];
    return r;
}

- (K93ThemeMode)themeMode {
    [_stateLock lock];
    K93ThemeMode m = _enhanceConfig.themeMode;
    [_stateLock unlock];
    return m;
}

- (K93ScanEnhanceConfig)enhanceConfig {
    [_stateLock lock];
    K93ScanEnhanceConfig cfg = _enhanceConfig;
    [_stateLock unlock];
    return cfg;
}

- (void)setFrame:(CGRect)frame {
    CGSize oldSize = self.bounds.size;
    [super setFrame:frame];
    CGSize newSize = self.bounds.size;
    BOOL sizeChanged = (fabs(oldSize.width - newSize.width) > 0.5 ||
                        fabs(oldSize.height - newSize.height) > 0.5);
    [_stateLock lock];
    _renderBounds = self.bounds;
    BOOL shouldClear = (sizeChanged && !_invalidated);
    if (shouldClear) {
        _generation++;
    }
    [_stateLock unlock];
    if (shouldClear && [NSThread isMainThread]) {
        [self.layer setNeedsDisplay];
    }
}

- (void)setBounds:(CGRect)bounds {
    CGSize oldSize = self.bounds.size;
    [super setBounds:bounds];
    CGSize newSize = bounds.size;
    BOOL sizeChanged = (fabs(oldSize.width - newSize.width) > 0.5 ||
                        fabs(oldSize.height - newSize.height) > 0.5);
    [_stateLock lock];
    _renderBounds = bounds;
    BOOL shouldClear = (sizeChanged && !_invalidated);
    if (shouldClear) {
        _generation++;
    }
    [_stateLock unlock];
    if (shouldClear && [NSThread isMainThread]) {
        [self.layer setNeedsDisplay];
    }
}

- (void)configureWithDocument:(nullable K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme {
    [self configureWithDocument:document
                      pageIndex:pageIndex
                       cropRect:cropRect
                  enhanceConfig:K93ScanEnhanceConfigDefault(theme)];
}

- (void)configureWithDocument:(nullable K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig {
    [_stateLock lock];
    _generation++;
    _document = document;
    _pageIndex = pageIndex;
    _cropRect = cropRect;
    _renderBounds = self.bounds;
    _enhanceConfig = enhanceConfig;
    _invalidated = NO;
    [_stateLock unlock];

    if ([NSThread isMainThread]) {
        [self.layer setNeedsDisplay];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.layer setNeedsDisplay];
        });
    }
}

- (void)cancelAndClear {
    [_stateLock lock];
    _generation++;
    _document = nil;
    _pageIndex = -1;
    _cropRect = CGRectZero;
    [_stateLock unlock];

    if ([NSThread isMainThread]) {
        [self.layer setNeedsDisplay];
    } else {
        CALayer *layer = self.layer;
        dispatch_async(dispatch_get_main_queue(), ^{
            [layer setNeedsDisplay];
        });
    }
}

- (void)invalidate {
    [_stateLock lock];
    _invalidated = YES;
    _generation++;
    _document = nil;
    _pageIndex = -1;
    _cropRect = CGRectZero;
    [_stateLock unlock];

    if ([NSThread isMainThread]) {
        if (self.layer.delegate == self) {
            self.layer.delegate = nil;
        }
    } else {
        CALayer *layer = self.layer;
        dispatch_async(dispatch_get_main_queue(), ^{
            layer.delegate = nil;
        });
    }
}

/* Override drawRect: empty so UIKit delegates tile rendering to drawLayer:inContext: */
- (void)drawRect:(CGRect)rect {
    (void)rect;
}

- (void)drawLayer:(CALayer *)layer inContext:(CGContextRef)ctx {
    if (ctx == NULL) {
        return;
    }

    K93DjVuDocument *doc = nil;
    NSInteger pageIdx = -1;
    CGRect crop = CGRectZero;
    CGRect viewBounds = CGRectZero;
    K93ScanEnhanceConfig cfg = K93ScanEnhanceConfigDefault(K93ThemeModeDay);
    uint64_t gen = 0;
    BOOL isInvalid = YES;

    [_stateLock lock];
    isInvalid = _invalidated;
    doc = _document;
    pageIdx = _pageIndex;
    crop = _cropRect;
    viewBounds = _renderBounds;
    cfg = _enhanceConfig;
    gen = _generation;
    [_stateLock unlock];

    if (isInvalid || !doc || pageIdx < 0 || CGRectIsEmpty(crop)) {
        return;
    }

    if (CGRectIsEmpty(viewBounds)) {
        viewBounds = layer.bounds;
    }
    if (viewBounds.size.width <= 1.0 || viewBounds.size.height <= 1.0) {
        return;
    }

    CGRect clipBox = CGContextGetClipBoundingBox(ctx);
    CGRect drawRect = CGRectIntersection(clipBox, viewBounds);
    if (CGRectIsEmpty(drawRect) || drawRect.size.width < 0.5 || drawRect.size.height < 0.5) {
        return;
    }

    CGAffineTransform ctm = CGContextGetCTM(ctx);
    CGFloat scaleX = hypot(ctm.a, ctm.b);
    CGFloat scaleY = hypot(ctm.c, ctm.d);
    if (scaleX < 0.1) scaleX = 1.0;
    if (scaleY < 0.1) scaleY = 1.0;

    CGSize pixelSize = CGSizeMake(ceil(drawRect.size.width * scaleX),
                                  ceil(drawRect.size.height * scaleY));
    if (pixelSize.width < 1.0 || pixelSize.height < 1.0) {
        return;
    }

    CGRect normalizedTile = CGRectMake((drawRect.origin.x - viewBounds.origin.x) / viewBounds.size.width,
                                       (drawRect.origin.y - viewBounds.origin.y) / viewBounds.size.height,
                                       drawRect.size.width / viewBounds.size.width,
                                       drawRect.size.height / viewBounds.size.height);

    __weak typeof(self) weakSelf = self;
    BOOL (^cancelBlock)(void) = ^BOOL {
        K93TiledDjVuView *strongSelf = weakSelf;
        if (!strongSelf) {
            return YES;
        }
        [strongSelf->_stateLock lock];
        BOOL cancelled = (strongSelf->_invalidated || strongSelf->_generation != gen || strongSelf->_document == nil);
        [strongSelf->_stateLock unlock];
        return cancelled;
    };

    double tileT0 = CACurrentMediaTime();
    CGImageRef tileImg = [doc createTileImageForPage:pageIdx
                                            cropRect:crop
                                      normalizedTile:normalizedTile
                                           pixelSize:pixelSize
                                       enhanceConfig:cfg
                                         cancelCheck:cancelBlock];
    if (!tileImg) {
        return;
    }

    if (!cancelBlock()) {
        CGContextSaveGState(ctx);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        /* Flip vertically around drawRect because UIView's CGContext has top-left origin */
        CGContextTranslateCTM(ctx, drawRect.origin.x, drawRect.origin.y + drawRect.size.height);
        CGContextScaleCTM(ctx, 1.0, -1.0);
        CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, drawRect.size.width, drawRect.size.height), tileImg);
        CGContextRestoreGState(ctx);
        double tileMs = (CACurrentMediaTime() - tileT0) * 1000.0;
        [K93ReaderTelemetry recordPageRenderFormat:@"DjVu"
                                         pageIndex:pageIdx
                                        durationMs:tileMs];
    }

    CGImageRelease(tileImg);
}

@end
