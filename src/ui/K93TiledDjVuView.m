#import "K93TiledDjVuView.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

@interface K93TiledDjVuView () {
    NSLock *_stateLock;
    K93DjVuDocument *_document;
    NSInteger _pageIndex;
    CGRect _cropRect;
    K93ThemeMode _themeMode;
    NSUInteger _generation;
}
@end

@implementation K93TiledDjVuView

+ (Class)layerClass {
    return [CATiledLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _stateLock = [[NSLock alloc] init];
        _pageIndex = -1;
        _cropRect = CGRectZero;
        _themeMode = K93ThemeModeDay;
        _generation = 0;

        self.opaque = NO;
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;

        CATiledLayer *tiledLayer = (CATiledLayer *)self.layer;
        tiledLayer.levelsOfDetail = 4;
        tiledLayer.levelsOfDetailBias = 3;
        tiledLayer.tileSize = CGSizeMake(512.0, 512.0);
        CGFloat scale = [UIScreen mainScreen].scale;
        tiledLayer.contentsScale = (scale > 0.0) ? scale : 1.0;
        self.contentScaleFactor = tiledLayer.contentsScale;
    }
    return self;
}

- (void)dealloc {
    [self cancelAndClear];
    self.layer.delegate = nil;
}

- (void)configureWithDocument:(nullable K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme {
    [_stateLock lock];
    _generation++;
    _document = document;
    _pageIndex = pageIndex;
    _cropRect = cropRect;
    _themeMode = theme;
    [_stateLock unlock];

    self.layer.contents = nil;
    [self.layer setNeedsDisplay];
}

- (void)cancelAndClear {
    [_stateLock lock];
    _generation++;
    _document = nil;
    _pageIndex = -1;
    _cropRect = CGRectZero;
    [_stateLock unlock];

    self.layer.contents = nil;
}

/* Override drawRect: empty so UIKit delegates tile rendering to drawLayer:inContext: */
- (void)drawRect:(CGRect)rect {
    (void)rect;
}

- (void)drawLayer:(CALayer *)layer inContext:(CGContextRef)ctx {
    K93DjVuDocument *doc = nil;
    NSInteger pageIdx = -1;
    CGRect crop = CGRectZero;
    K93ThemeMode theme = K93ThemeModeDay;
    NSUInteger gen = 0;

    [_stateLock lock];
    doc = _document;
    pageIdx = _pageIndex;
    crop = _cropRect;
    theme = _themeMode;
    gen = _generation;
    [_stateLock unlock];

    if (!doc || pageIdx < 0 || CGRectIsEmpty(crop)) {
        return;
    }

    CGRect layerBounds = layer.bounds;
    if (layerBounds.size.width <= 1.0 || layerBounds.size.height <= 1.0) {
        return;
    }

    CGRect clipBox = CGContextGetClipBoundingBox(ctx);
    CGRect drawRect = CGRectIntersection(clipBox, layerBounds);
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

    CGRect normalizedTile = CGRectMake((drawRect.origin.x - layerBounds.origin.x) / layerBounds.size.width,
                                       (drawRect.origin.y - layerBounds.origin.y) / layerBounds.size.height,
                                       drawRect.size.width / layerBounds.size.width,
                                       drawRect.size.height / layerBounds.size.height);

    CGImageRef tileImg = [doc createTileImageForPage:pageIdx
                                            cropRect:crop
                                      normalizedTile:normalizedTile
                                           pixelSize:pixelSize
                                               theme:theme];
    if (!tileImg) {
        return;
    }

    /* Drop stale tile if page changed or view invalidated while decoding */
    BOOL stale = NO;
    [_stateLock lock];
    stale = (_generation != gen || _document == nil);
    [_stateLock unlock];

    if (!stale) {
        CGContextSaveGState(ctx);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        /* Flip vertically around drawRect because UIView's CGContext has top-left origin */
        CGContextTranslateCTM(ctx, drawRect.origin.x, drawRect.origin.y + drawRect.size.height);
        CGContextScaleCTM(ctx, 1.0, -1.0);
        CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, drawRect.size.width, drawRect.size.height), tileImg);
        CGContextRestoreGState(ctx);
    }

    CGImageRelease(tileImg);
}

@end
