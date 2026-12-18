#import "K93TiledPDFView.h"
#import "K93ReaderTelemetry.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

@implementation K93FastTiledLayer

+ (CFTimeInterval)fadeDuration {
    return 0.0;
}

@end

@interface K93TiledPDFView () {
    NSLock *_stateLock;
    K93PDFDocument *_pdfDoc;
    NSInteger _pageIndex;
    CGRect _cropRect;
    CGRect _renderBounds;
    K93ScanEnhanceConfig _enhanceConfig;
    uint64_t _generation;
    BOOL _invalidated;
}
@end

@implementation K93TiledPDFView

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

    CGFloat screenScale = [UIScreen mainScreen].scale;
    if (screenScale < 1.0) {
        screenScale = 1.0;
    }

    K93FastTiledLayer *tiledLayer = (K93FastTiledLayer *)self.layer;
    tiledLayer.levelsOfDetail = 4;
    tiledLayer.levelsOfDetailBias = 3;
    tiledLayer.tileSize = CGSizeMake(256.0f, 256.0f);
    tiledLayer.contentsScale = screenScale;
    self.contentScaleFactor = screenScale;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self commonInit];
    }
    return self;
}

- (instancetype)initWithFrame:(CGRect)frame
                     document:(K93PDFDocument *)document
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
                     document:(K93PDFDocument *)document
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
    _pdfDoc = nil;
    [_stateLock unlock];

    if (self.layer.delegate == self) {
        self.layer.delegate = nil;
    }
}

- (K93PDFDocument *)pdfDocument {
    [_stateLock lock];
    K93PDFDocument *doc = _pdfDoc;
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

- (void)configureWithDocument:(nullable K93PDFDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme {
    [self configureWithDocument:document
                      pageIndex:pageIndex
                       cropRect:cropRect
                  enhanceConfig:K93ScanEnhanceConfigDefault(theme)];
}

- (void)configureWithDocument:(nullable K93PDFDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig {
    [_stateLock lock];
    _pdfDoc = document;
    _pageIndex = pageIndex;
    _cropRect = cropRect;
    _enhanceConfig = enhanceConfig;
    _renderBounds = self.bounds;
    _invalidated = NO;
    _generation++;
    [_stateLock unlock];

    if ([NSThread isMainThread]) {
        [self.layer setNeedsDisplay];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.layer setNeedsDisplay];
        });
    }
}

- (void)invalidate {
    [_stateLock lock];
    _invalidated = YES;
    _generation++;
    _pdfDoc = nil;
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

- (void)drawRect:(CGRect)rect {
    /* Intentionally empty: CATiledLayer renders tiles on background threads via drawLayer:inContext:. */
    (void)rect;
}

- (void)drawLayer:(CALayer *)layer inContext:(CGContextRef)ctx {
    if (ctx == NULL) {
        return;
    }

    K93PDFDocument *doc = nil;
    NSInteger pageIdx = -1;
    CGRect crop = CGRectZero;
    CGRect viewBounds = CGRectZero;
    K93ScanEnhanceConfig cfg = K93ScanEnhanceConfigDefault(K93ThemeModeDay);
    uint64_t myGen = 0;
    BOOL isInvalid = YES;

    [_stateLock lock];
    isInvalid = _invalidated;
    doc = _pdfDoc;
    pageIdx = _pageIndex;
    crop = _cropRect;
    viewBounds = _renderBounds;
    cfg = _enhanceConfig;
    myGen = _generation;
    [_stateLock unlock];

    if (isInvalid || doc == nil || pageIdx < 0) {
        return;
    }
    if (CGRectIsEmpty(viewBounds)) {
        viewBounds = layer.bounds;
    }
    if (CGRectIsEmpty(viewBounds)) {
        return;
    }

    double tileT0 = CACurrentMediaTime();
    __weak typeof(self) weakSelf = self;
    [doc drawPage:pageIdx
         cropRect:crop
         inBounds:viewBounds
        inContext:ctx
    enhanceConfig:cfg
      cancelCheck:^BOOL {
          K93TiledPDFView *strongSelf = weakSelf;
          if (!strongSelf) {
              return YES;
          }
          [strongSelf->_stateLock lock];
          BOOL cancelled = (strongSelf->_invalidated || strongSelf->_generation != myGen);
          [strongSelf->_stateLock unlock];
          return cancelled;
      }];
    double tileMs = (CACurrentMediaTime() - tileT0) * 1000.0;
    [K93ReaderTelemetry recordPageRenderFormat:@"PDF"
                                     pageIndex:pageIdx
                                    durationMs:tileMs];
}

#pragma mark - Sharp 4x Vector Zoom Self-Test

typedef struct {
    double meanLaplacian;
    double meanLuma;
    double meanR;
    double meanG;
    double meanB;
    int maxGrad;
    NSInteger sharpPixels;
} K93TileSharpnessMetrics;

static uint8_t *k93_render_tile_rgba(K93TiledPDFView *tiledView,
                                     CGPoint tileOrigin,
                                     CGFloat zoomScale,
                                     size_t tilePx) {
    size_t bytesPerRow = tilePx * 4U;
    size_t totalBytes = bytesPerRow * tilePx;
    uint8_t *rgba = (uint8_t *)malloc(totalBytes);
    if (rgba == NULL) {
        return NULL;
    }
    memset(rgba, 255, totalBytes);

    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo info = (CGBitmapInfo)(kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef ctx = CGBitmapContextCreate(rgba, tilePx, tilePx, 8, bytesPerRow, rgb, info);
    CGColorSpaceRelease(rgb);
    if (ctx == NULL) {
        free(rgba);
        return NULL;
    }

    /* Exact CATiledLayer tile CTM: top-left UIKit origin scaled by zoomScale at tileOrigin */
    CGContextTranslateCTM(ctx, 0.0, (CGFloat)tilePx);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextScaleCTM(ctx, zoomScale, zoomScale);
    CGContextTranslateCTM(ctx, -tileOrigin.x, -tileOrigin.y);

    [tiledView drawLayer:tiledView.layer inContext:ctx];

    CGContextRelease(ctx);
    return rgba;
}

static uint8_t *k93_upscale_rgba(const uint8_t *srcRGBA, size_t srcDim, size_t dstDim) {
    if (srcRGBA == NULL || srcDim == 0 || dstDim == 0) {
        return NULL;
    }
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo info = (CGBitmapInfo)(kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);

    CGContextRef srcCtx = CGBitmapContextCreate((void *)srcRGBA, srcDim, srcDim, 8, srcDim * 4U, rgb, info);
    if (srcCtx == NULL) {
        CGColorSpaceRelease(rgb);
        return NULL;
    }
    CGImageRef srcImg = CGBitmapContextCreateImage(srcCtx);
    CGContextRelease(srcCtx);
    if (srcImg == NULL) {
        CGColorSpaceRelease(rgb);
        return NULL;
    }

    size_t dstBytes = dstDim * dstDim * 4U;
    uint8_t *dstRGBA = (uint8_t *)malloc(dstBytes);
    if (dstRGBA == NULL) {
        CGImageRelease(srcImg);
        CGColorSpaceRelease(rgb);
        return NULL;
    }
    memset(dstRGBA, 255, dstBytes);

    CGContextRef dstCtx = CGBitmapContextCreate(dstRGBA, dstDim, dstDim, 8, dstDim * 4U, rgb, info);
    CGColorSpaceRelease(rgb);
    if (dstCtx == NULL) {
        free(dstRGBA);
        CGImageRelease(srcImg);
        return NULL;
    }
    CGContextSetInterpolationQuality(dstCtx, kCGInterpolationHigh);
    CGContextDrawImage(dstCtx, CGRectMake(0.0, 0.0, (CGFloat)dstDim, (CGFloat)dstDim), srcImg);
    CGContextRelease(dstCtx);
    CGImageRelease(srcImg);
    return dstRGBA;
}

static K93TileSharpnessMetrics k93_measure_tile_metrics(const uint8_t *rgba, size_t dim) {
    K93TileSharpnessMetrics m;
    memset(&m, 0, sizeof(m));
    if (rgba == NULL || dim < 4) {
        return m;
    }

    size_t totalPx = dim * dim;
    uint8_t *luma = (uint8_t *)malloc(totalPx);
    if (luma == NULL) {
        return m;
    }

    double sumR = 0.0, sumG = 0.0, sumB = 0.0, sumL = 0.0;
    const uint8_t *p = rgba;
    for (size_t i = 0; i < totalPx; i++, p += 4) {
        uint8_t r = p[0], g = p[1], b = p[2];
        uint8_t y = (uint8_t)((r * 77 + g * 150 + b * 29) >> 8);
        luma[i] = y;
        sumR += (double)r;
        sumG += (double)g;
        sumB += (double)b;
        sumL += (double)y;
    }

    double lapSum = 0.0;
    int maxGrad = 0;
    NSInteger sharpPixels = 0;

    for (size_t y = 1; y < dim - 1; y++) {
        const uint8_t *rowPrev = luma + (y - 1) * dim;
        const uint8_t *rowCurr = luma + y * dim;
        const uint8_t *rowNext = luma + (y + 1) * dim;
        for (size_t x = 1; x < dim - 1; x++) {
            int c = (int)rowCurr[x];
            int dx = abs((int)rowCurr[x + 1] - c);
            int dy = abs((int)rowNext[x] - c);
            int g = (dx > dy) ? dx : dy;
            if (g > maxGrad) {
                maxGrad = g;
            }
            if (g >= 48) {
                sharpPixels++;
            }
            int lap = 4 * c - (int)rowCurr[x - 1] - (int)rowCurr[x + 1] - (int)rowPrev[x] - (int)rowNext[x];
            lapSum += (double)(lap * lap);
        }
    }
    free(luma);

    double interiorCount = (double)((dim - 2) * (dim - 2));
    double norm = (double)totalPx * 255.0;
    m.meanLaplacian = (interiorCount > 0.0) ? (lapSum / interiorCount) : 0.0;
    m.meanLuma = (norm > 0.0) ? (sumL / norm) : 0.0;
    m.meanR = (norm > 0.0) ? (sumR / norm) : 0.0;
    m.meanG = (norm > 0.0) ? (sumG / norm) : 0.0;
    m.meanB = (norm > 0.0) ? (sumB / norm) : 0.0;
    m.maxGrad = maxGrad;
    m.sharpPixels = sharpPixels;
    return m;
}

+ (BOOL)runSharpZoomSelfTestForPDFAtPath:(NSString *)path log:(nullable NSMutableString *)log {
    if (path.length == 0) {
        [log appendString:@"empty PDF path"];
        return NO;
    }

    K93PDFDocument *doc = [[K93PDFDocument alloc] initWithFilePath:path];
    if (!doc || doc.pageCount <= 0) {
        [log appendFormat:@"failed to open PDF at %@", path.lastPathComponent];
        return NO;
    }

    /* Verify K93FastTiledLayer configuration on a real K93TiledPDFView instance */
    K93TiledPDFView *tiledView = [[K93TiledPDFView alloc] initWithFrame:CGRectMake(0.0, 0.0, 768.0, 1024.0)];
    BOOL isTiledLayer = ([[K93TiledPDFView layerClass] isEqual:[K93FastTiledLayer class]] &&
                         [tiledView.layer isKindOfClass:[K93FastTiledLayer class]]);
    K93FastTiledLayer *tl = isTiledLayer ? (K93FastTiledLayer *)tiledView.layer : nil;
    BOOL layerConfigOK = (tl != nil &&
                          [K93FastTiledLayer fadeDuration] == 0.0 &&
                          tl.levelsOfDetail == 4 &&
                          tl.levelsOfDetailBias == 3 &&
                          fabs(tl.tileSize.width - 256.0) < 0.5 &&
                          fabs(tl.tileSize.height - 256.0) < 0.5);

    const size_t tilePx = 512;
    const CGFloat zoomScale = 4.0;
    const CGFloat tilePts = (CGFloat)tilePx / zoomScale; /* 128x128 view pts at 4x = 512x512 px */
    const CGSize viewport = CGSizeMake(768.0, 1024.0);

    static const CGFloat kCandFX[5] = { 0.50, 0.35, 0.50, 0.30, 0.65 };
    static const CGFloat kCandFY[5] = { 0.50, 0.35, 0.25, 0.60, 0.45 };

    NSInteger maxScanPages = MIN(doc.pageCount, (NSInteger)8);
    NSInteger bestPage = 0;
    CGRect bestCrop = CGRectZero;
    CGRect bestViewBounds = CGRectMake(0.0, 0.0, 768.0, 1024.0);
    CGPoint bestTileOrigin = CGPointZero;
    K93TileSharpnessMetrics best4x;
    memset(&best4x, 0, sizeof(best4x));
    BOOL foundStrongTile = NO;

    for (NSInteger p = 0; p < maxScanPages && !foundStrongTile; p++) {
        CGRect cropBox = [doc autoCropBoxForPage:p mode:K93PDFCropModeAutoCrop];
        if (CGRectIsEmpty(cropBox)) {
            cropBox = [doc mediaBoxForPage:p];
        }
        if (CGRectIsEmpty(cropBox) || cropBox.size.height <= 1.0) {
            continue;
        }

        CGFloat aspect = cropBox.size.width / cropBox.size.height;
        CGSize fitSize;
        if (viewport.width / viewport.height > aspect) {
            fitSize = CGSizeMake(viewport.height * aspect, viewport.height);
        } else {
            fitSize = CGSizeMake(viewport.width, viewport.width / fmax(0.1, aspect));
        }
        CGRect viewBounds = CGRectMake(0.0, 0.0, fitSize.width, fitSize.height);
        tiledView.frame = viewBounds;
        [tiledView configureWithDocument:doc pageIndex:p cropRect:cropBox theme:K93ThemeModeDay];

        for (int c = 0; c < 5; c++) {
            CGFloat maxOX = fmax(0.0, viewBounds.size.width - tilePts);
            CGFloat maxOY = fmax(0.0, viewBounds.size.height - tilePts);
            CGPoint origin = CGPointMake(fmax(0.0, fmin(maxOX, kCandFX[c] * viewBounds.size.width - tilePts * 0.5)),
                                         fmax(0.0, fmin(maxOY, kCandFY[c] * viewBounds.size.height - tilePts * 0.5)));

            uint8_t *rgba = k93_render_tile_rgba(tiledView, origin, zoomScale, tilePx);
            if (!rgba) continue;
            K93TileSharpnessMetrics metrics = k93_measure_tile_metrics(rgba, tilePx);
            free(rgba);

            if (metrics.meanLaplacian > best4x.meanLaplacian) {
                best4x = metrics;
                bestPage = p;
                bestCrop = cropBox;
                bestViewBounds = viewBounds;
                bestTileOrigin = origin;
            }
            if (metrics.sharpPixels >= 400 && metrics.maxGrad >= 160 && metrics.meanLaplacian >= 200.0) {
                foundStrongTile = YES;
                break;
            }
        }
    }

    /* Render 1x baseline of the exact same 128x128 tile region and bilinear-upscale to 512x512 */
    tiledView.frame = bestViewBounds;
    [tiledView configureWithDocument:doc pageIndex:bestPage cropRect:bestCrop theme:K93ThemeModeDay];

    K93TileSharpnessMetrics base1x;
    memset(&base1x, 0, sizeof(base1x));
    uint8_t *rgba1xSmall = k93_render_tile_rgba(tiledView, bestTileOrigin, 1.0, (size_t)tilePts);
    if (rgba1xSmall != NULL) {
        uint8_t *rgba1xUp = k93_upscale_rgba(rgba1xSmall, (size_t)tilePts, tilePx);
        free(rgba1xSmall);
        if (rgba1xUp != NULL) {
            base1x = k93_measure_tile_metrics(rgba1xUp, tilePx);
            free(rgba1xUp);
        }
    }

    double sharpnessGain = (base1x.meanLaplacian > 1e-3)
        ? (best4x.meanLaplacian / base1x.meanLaplacian)
        : (best4x.meanLaplacian > 10.0 ? 10.0 : 0.0);

    /* Verify Night & Sepia vector themes on the same 4x tile (crisp edges, zero blur) */
    K93TileSharpnessMetrics night4x;
    memset(&night4x, 0, sizeof(night4x));
    [tiledView configureWithDocument:doc pageIndex:bestPage cropRect:bestCrop theme:K93ThemeModeNight];
    uint8_t *rgbaNight = k93_render_tile_rgba(tiledView, bestTileOrigin, zoomScale, tilePx);
    if (rgbaNight != NULL) {
        night4x = k93_measure_tile_metrics(rgbaNight, tilePx);
        free(rgbaNight);
    }

    K93TileSharpnessMetrics sepia4x;
    memset(&sepia4x, 0, sizeof(sepia4x));
    [tiledView configureWithDocument:doc pageIndex:bestPage cropRect:bestCrop theme:K93ThemeModeSepia];
    uint8_t *rgbaSepia = k93_render_tile_rgba(tiledView, bestTileOrigin, zoomScale, tilePx);
    if (rgbaSepia != NULL) {
        sepia4x = k93_measure_tile_metrics(rgbaSepia, tilePx);
        free(rgbaSepia);
    }

    [tiledView invalidate];
    [doc clearCache];

    BOOL sharpOK = (best4x.sharpPixels >= 80 && best4x.maxGrad >= 80 && sharpnessGain > 1.25);
    BOOL nightOK = (night4x.maxGrad >= 60 && night4x.meanLuma < 0.45 &&
                    (best4x.meanLuma <= 0.45 || night4x.meanLuma < best4x.meanLuma));
    BOOL sepiaOK = (sepia4x.maxGrad >= 60 && sepia4x.meanR >= sepia4x.meanB);
    BOOL allOK = (layerConfigOK && sharpOK && nightOK && sepiaOK);

    [log appendFormat:@"file=%@ page=%ld/%ld tile=%lux%lu@4x lod=%lu/%lu lap4x=%.1f lap1x=%.1f gain=%.2fx maxGrad=%d sharpPx=%ld dayLuma=%.2f nightLuma=%.2f nightGrad=%d sepiaOK=%d",
     path.lastPathComponent,
     (long)(bestPage + 1), (long)doc.pageCount,
     (unsigned long)tilePx, (unsigned long)tilePx,
     (unsigned long)(tl ? tl.levelsOfDetail : 0),
     (unsigned long)(tl ? tl.levelsOfDetailBias : 0),
     best4x.meanLaplacian, base1x.meanLaplacian, sharpnessGain,
     best4x.maxGrad, (long)best4x.sharpPixels,
     best4x.meanLuma, night4x.meanLuma, night4x.maxGrad,
     sepiaOK ? 1 : 0];

    return allOK;
}

@end
