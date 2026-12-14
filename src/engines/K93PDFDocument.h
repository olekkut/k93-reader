#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * Native CGPDFDocument + CGPDFPage rendering engine with:
 * - KOReader-style Smart Auto-Margin-Crop (per-page & odd/even consistent bounding box)
 * - Fast Night & Sepia RGBA pixel LUT/invert filters
 * - PDF Outlines (TOC) extraction
 * - Background (page+1)/(page-1) underlay & Auto-Crop pre-heat with generation cancellation
 * - Strict 2-page LRU pre-heat cache (< 25 MB peak RSS budget on 512 MB iPad 2)
 */
@interface K93PDFDocument : NSObject

@property (nonatomic, readonly, copy) NSString *filePath;
@property (nonatomic, readonly) NSInteger pageCount;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *author;
@property (nonatomic, readonly, copy) NSArray<K93TOCItem *> *tableOfContents;

- (nullable instancetype)initWithFilePath:(NSString *)filePath;

/* 0-based pageIndex. Returns CGRectZero if out of bounds. */
- (CGRect)mediaBoxForPage:(NSInteger)pageIndex;

/*
 * Computes normalized or PDF-space content bounding box (in PDF page coordinates,
 * rotated/upright mediaBox space) using a fast ~180px wide grayscale scan.
 * - K93PDFCropModeAutoCrop: per-page tight content box + small breathing margin.
 * - K93PDFCropModeAutoCropOddEven: consistent union box across sampled odd/even pages.
 * - Other modes: returns full upright page rect.
 */
- (CGRect)autoCropBoxForPage:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode;

/* Computes aspect-fitted 1x underlay target size for cropRect inside viewportSize. */
+ (CGSize)targetSizeForCropRect:(CGRect)cropRect
                     inViewport:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode;

/* Renders page into UIImage with specified crop mode and theme color filter (Night/Sepia LUT). */
- (nullable UIImage *)renderPage:(NSInteger)pageIndex
                      targetSize:(CGSize)targetSize
                           scale:(CGFloat)scale
                        cropMode:(K93PDFCropMode)cropMode
                           theme:(K93ThemeMode)theme;

/* Renders arbitrary sub-rect (in upright PDF page coordinates) for pinch-zoom crisp redraw. */
- (nullable UIImage *)renderPage:(NSInteger)pageIndex
                        cropRect:(CGRect)cropRect
                      targetSize:(CGSize)targetSize
                           scale:(CGFloat)scale
                           theme:(K93ThemeMode)theme;

/* Renders a 1x underlay UIImage directly without populating the legacy LRU cache. */
- (nullable UIImage *)renderUnderlayForPage:(NSInteger)pageIndex
                                   cropRect:(CGRect)cropRect
                                 targetSize:(CGSize)targetSize
                                      theme:(K93ThemeMode)theme;

/*
 * Thread-safe vector draw directly into a UIKit-oriented CGContext (top-left origin,
 * matching CATiledLayer's drawLayer:inContext:).
 * - Serializes CGPDFPage access per document for iOS 8 thread safety.
 * - Preserves page rotation and exact cropRect (Smart Auto-Margin-Crop / Odd-Even / Full).
 * - Applies Day / Sepia / E-Ink / Night themes via CoreGraphics blend modes (crisp vectors,
 *   zero extra tile bitmap allocation).
 * - Optional cancelCheck block allows stale background tiles to abort before rasterization.
 */
- (BOOL)drawPage:(NSInteger)pageIndex
        cropRect:(CGRect)cropRect
        inBounds:(CGRect)viewBounds
       inContext:(CGContextRef)ctx
           theme:(K93ThemeMode)theme
     cancelCheck:(nullable BOOL (^)(void))cancelCheck;

/*
 * Asynchronously pre-heats (pageIndex + 1) and (pageIndex - 1) on a low-priority serial GCD queue:
 * - Computes Smart Auto-Crop rect and renders 1x underlay UIImage.
 * - Bumps generation token to cleanly cancel/supersede any older in-flight pre-heat work.
 * - Immediately evicts cached entries outside {pageIndex - 1, pageIndex + 1} (strict 2-page cap).
 */
- (void)preheatNeighborsForPage:(NSInteger)pageIndex
                   viewportSize:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode
                          theme:(K93ThemeMode)theme;

/*
 * Synchronous lookup of a pre-heated 1x underlay + Auto-Crop rect (never blocks on render queue).
 * Returns nil on cache miss; on hit, populates outCropRect (if non-NULL) and returns cached UIImage.
 */
- (nullable UIImage *)preheatedUnderlayForPage:(NSInteger)pageIndex
                                  viewportSize:(CGSize)viewportSize
                                      cropMode:(K93PDFCropMode)cropMode
                                         theme:(K93ThemeMode)theme
                                   outCropRect:(nullable CGRect *)outCropRect;

/*
 * Seeds an already-rendered 1x underlay & cropRect into the pre-heat cache (e.g., promoting
 * the previous page as the (page-1) neighbor on turn) while enforcing the strict 2-page LRU cap.
 */
- (void)seedPreheatUnderlay:(UIImage *)image
                   cropRect:(CGRect)cropRect
                    forPage:(NSInteger)pageIndex
               viewportSize:(CGSize)viewportSize
                   cropMode:(K93PDFCropMode)cropMode
                      theme:(K93ThemeMode)theme;

/* Cancels any pending/in-flight background pre-heat work via generation token bump. */
- (void)cancelPendingPreheat;

/* Pre-heat cache introspection & deterministic test synchronization (thread-safe). */
@property (nonatomic, readonly) NSUInteger preheatCacheCount;
@property (nonatomic, readonly) NSUInteger preheatCacheBytes;
- (BOOL)hasPreheatedPage:(NSInteger)pageIndex;
- (BOOL)waitForPreheatWithTimeout:(NSTimeInterval)timeout;

/* Legacy background pre-render into strict 2-page LRU cache (kept for backwards compatibility). */
- (void)prerenderPageAsync:(NSInteger)pageIndex
                targetSize:(CGSize)targetSize
                     scale:(CGFloat)scale
                  cropMode:(K93PDFCropMode)cropMode
                     theme:(K93ThemeMode)theme;

/* Cover thumbnail for library grid/list. */
- (nullable UIImage *)thumbnailForCoverSize:(CGSize)size;

/* Flushes pre-heat, legacy LRU, and crop caches immediately (call on memory warning / close). */
- (void)clearCache;

@end

NS_ASSUME_NONNULL_END
