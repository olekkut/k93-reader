#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * Native DjVuLibre (ddjvuapi) rendering engine with:
 * - Page count, upright dimensions & DPI, DjVu metadata & outline (TOC)
 * - Smart Auto-Margin-Crop (per-page & odd/even consistent bounding box)
 * - On-demand zoomed sub-rectangle tile rendering via ddjvu_page_render()
 * - Fast Night, Sepia & E-Ink RGBA pixel LUT filters
 * - Bounded memory caches (< 16 MB total bitmap + 8 MB DjVuLibre cache) for 512 MB iPad 2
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

/*
 * Direct on-demand tile renderer for CATiledLayer:
 * Renders normalizedTile (in [0..1] x [0..1] relative to cropRect, top-left origin)
 * at pixelSize directly via ddjvu_page_render() + theme LUT.
 * Caller owns returned CGImageRef and must call CGImageRelease().
 */
- (nullable CGImageRef)createTileImageForPage:(NSInteger)pageIndex
                                     cropRect:(CGRect)cropRect
                               normalizedTile:(CGRect)normalizedTile
                                    pixelSize:(CGSize)pixelSize
                                        theme:(K93ThemeMode)theme CF_RETURNS_RETAINED;

/* Background pre-render into strict 2-page LRU cache (< 16 MB budget). */
- (void)prerenderPageAsync:(NSInteger)pageIndex
                targetSize:(CGSize)targetSize
                     scale:(CGFloat)scale
                  cropMode:(K93PDFCropMode)cropMode
                     theme:(K93ThemeMode)theme;

/* Cover thumbnail for library grid/list. */
- (nullable UIImage *)thumbnailForCoverSize:(CGSize)size;

/* Flushes LRU bitmap cache and DjVuLibre internal cache immediately (call on memory warning). */
- (void)clearCache;

/* Self-test helper: verifies open, page count, dimensions, Auto-Crop, and 4x zoomed tile render. */
+ (BOOL)runSelfTestForDjVuAtPath:(NSString *)path log:(NSMutableString *)log;

@end

NS_ASSUME_NONNULL_END
