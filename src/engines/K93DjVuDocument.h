#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import "K93BookModel.h"
#import "K93ScanEnhancer.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * Native DjVuLibre (ddjvuapi) rendering engine with:
 * - Page count, upright dimensions & DPI, DjVu metadata & outline (TOC)
 * - Smart Auto-Margin-Crop (per-page & odd/even consistent bounding box)
 * - On-demand zoomed sub-rectangle tile rendering via ddjvu_page_render() with cancelCheck
 * - Fast Night, Sepia & E-Ink RGBA pixel LUT filters
 * - Background (page+1)/(page-1) underlay & Auto-Crop pre-heat with generation cancellation
 * - Bounded memory caches (strict 2-page LRU cap + 8 MB DjVuLibre cache) for 512 MB iPad 2
 */
@interface K93DjVuDocument : NSObject

@property (nonatomic, readonly, copy) NSString *filePath;
@property (nonatomic, readonly) NSInteger pageCount;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *author;
@property (nonatomic, readonly, copy) NSArray<K93TOCItem *> *tableOfContents;

- (nullable instancetype)initWithFilePath:(NSString *)filePath;

/* 0-based pageIndex. Returns upright pixel dimensions (width x height) or CGSizeZero. */
- (CGSize)pageSizeForPage:(NSInteger)pageIndex;

/* 0-based pageIndex. Returns page DPI (defaults to 300 if unspecified). */
- (NSInteger)dpiForPage:(NSInteger)pageIndex;

/* 0-based pageIndex. Returns CGRectMake(0, 0, pageW, pageH) in top-left page pixel coordinates. */
- (CGRect)mediaBoxForPage:(NSInteger)pageIndex;

/*
 * Computes content bounding box in top-left page pixel coordinates using a fast ~180px grayscale scan.
 * - K93PDFCropModeAutoCrop: per-page tight content box + 2% breathing margin.
 * - K93PDFCropModeAutoCropOddEven: consistent union box across sampled odd/even pages.
 * - Other modes: full page rect.
 */
- (CGRect)autoCropBoxForPage:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode;

/* Resolves effective top-left DjVu crop rect for all modes including Manual & ManualOddEven. */
- (CGRect)cropRectForPage:(NSInteger)pageIndex
                     mode:(K93PDFCropMode)cropMode
              oddNormCrop:(CGRect)oddNormCrop
             evenNormCrop:(CGRect)evenNormCrop;

/* Computes aspect-fitted 1x underlay target size for cropRect inside viewportSize. */
+ (CGSize)targetSizeForCropRect:(CGRect)cropRect
                     inViewport:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode;

/* Renders page into UIImage (1x fast underlay / cached render) with crop mode and theme LUT. */
- (nullable UIImage *)renderPage:(NSInteger)pageIndex
                      targetSize:(CGSize)targetSize
                           scale:(CGFloat)scale
                        cropMode:(K93PDFCropMode)cropMode
                           theme:(K93ThemeMode)theme;

/* Renders arbitrary sub-rect (in top-left page pixel coordinates) into UIImage. */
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

- (nullable UIImage *)renderUnderlayForPage:(NSInteger)pageIndex
                                   cropRect:(CGRect)cropRect
                                 targetSize:(CGSize)targetSize
                              enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig;

/*
 * Direct on-demand tile renderer for CATiledLayer:
 * Renders normalizedTile (in [0..1] x [0..1] relative to cropRect, top-left origin)
 * at pixelSize directly via ddjvu_page_render() + Accelerate/vImage K93ScanEnhancer.
 * Caller owns returned CGImageRef and must call CGImageRelease().
 */
- (nullable CGImageRef)createTileImageForPage:(NSInteger)pageIndex
                                     cropRect:(CGRect)cropRect
                               normalizedTile:(CGRect)normalizedTile
                                    pixelSize:(CGSize)pixelSize
                                        theme:(K93ThemeMode)theme CF_RETURNS_RETAINED;

- (nullable CGImageRef)createTileImageForPage:(NSInteger)pageIndex
                                     cropRect:(CGRect)cropRect
                               normalizedTile:(CGRect)normalizedTile
                                    pixelSize:(CGSize)pixelSize
                                        theme:(K93ThemeMode)theme
                                  cancelCheck:(nullable BOOL (^)(void))cancelCheck CF_RETURNS_RETAINED;

- (nullable CGImageRef)createTileImageForPage:(NSInteger)pageIndex
                                     cropRect:(CGRect)cropRect
                               normalizedTile:(CGRect)normalizedTile
                                    pixelSize:(CGSize)pixelSize
                                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
                                  cancelCheck:(nullable BOOL (^)(void))cancelCheck CF_RETURNS_RETAINED;

/*
 * Asynchronously pre-heats (pageIndex + 1) and (pageIndex - 1) on a low-priority serial GCD queue:
 * - Computes Smart Auto-Crop rect and renders 1x underlay UIImage without disturbing _activePage.
 * - Bumps generation token to cleanly cancel/supersede any older in-flight pre-heat work.
 * - Immediately evicts cached entries outside {pageIndex - 1, pageIndex + 1} (strict 2-page cap).
 */
- (void)preheatNeighborsForPage:(NSInteger)pageIndex
                   viewportSize:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode
                          theme:(K93ThemeMode)theme;

- (void)preheatNeighborsForPage:(NSInteger)pageIndex
                   viewportSize:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode
                    oddNormCrop:(CGRect)oddNormCrop
                   evenNormCrop:(CGRect)evenNormCrop
                  enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig;

/*
 * Synchronous lookup of a pre-heated 1x underlay + Auto-Crop rect (never blocks on decode queue).
 * Returns nil on cache miss; on hit, populates outCropRect (if non-NULL) and returns cached UIImage.
 */
- (nullable UIImage *)preheatedUnderlayForPage:(NSInteger)pageIndex
                                  viewportSize:(CGSize)viewportSize
                                      cropMode:(K93PDFCropMode)cropMode
                                         theme:(K93ThemeMode)theme
                                   outCropRect:(nullable CGRect *)outCropRect;

- (nullable UIImage *)preheatedUnderlayForPage:(NSInteger)pageIndex
                                  viewportSize:(CGSize)viewportSize
                                      cropMode:(K93PDFCropMode)cropMode
                                 enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
                                   outCropRect:(nullable CGRect *)outCropRect;

- (nullable UIImage *)preheatedUnderlayForPage:(NSInteger)pageIndex
                                  viewportSize:(CGSize)viewportSize
                                      cropMode:(K93PDFCropMode)cropMode
                                   oddNormCrop:(CGRect)oddNormCrop
                                  evenNormCrop:(CGRect)evenNormCrop
                                 enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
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

- (void)seedPreheatUnderlay:(UIImage *)image
                   cropRect:(CGRect)cropRect
                    forPage:(NSInteger)pageIndex
               viewportSize:(CGSize)viewportSize
                   cropMode:(K93PDFCropMode)cropMode
              enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig;

- (void)seedPreheatUnderlay:(UIImage *)image
                   cropRect:(CGRect)cropRect
                    forPage:(NSInteger)pageIndex
               viewportSize:(CGSize)viewportSize
                   cropMode:(K93PDFCropMode)cropMode
                oddNormCrop:(CGRect)oddNormCrop
               evenNormCrop:(CGRect)evenNormCrop
              enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig;

/* Cancels any pending/in-flight background pre-heat work via generation token bump. */
- (void)cancelPendingPreheat;

/* Cancels pending pre-heat AND evicts cached pre-heated underlays (call when manual crop/mode changes). */
- (void)invalidatePreheatCache;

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

/* Flushes pre-heat, legacy LRU, crop caches and DjVuLibre internal cache immediately. */
- (void)clearCache;

/* Self-test helper: verifies open, page count, dimensions, Auto-Crop, and 4x zoomed tile render. */
+ (BOOL)runSelfTestForDjVuAtPath:(NSString *)path log:(NSMutableString *)log;

@end

NS_ASSUME_NONNULL_END
