#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import "K93BookModel.h"

/*
 * Native CGPDFDocument + CGPDFPage rendering engine with:
 * - KOReader-style Smart Auto-Margin-Crop (per-page & odd/even consistent bounding box)
 * - Fast Night & Sepia RGBA pixel LUT/invert filters
 * - PDF Outlines (TOC) extraction
 * - Strict 2-page LRU pre-render cache (< 25 MB peak bitmap budget)
 */
@interface K93PDFDocument : NSObject

@property (nonatomic, readonly, copy) NSString *filePath;
@property (nonatomic, readonly) NSInteger pageCount;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *author;
@property (nonatomic, readonly, copy) NSArray<K93TOCItem *> *tableOfContents;

- (instancetype)initWithFilePath:(NSString *)filePath;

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

/* Renders page into UIImage with specified crop mode and theme color filter (Night/Sepia LUT). */
- (UIImage *)renderPage:(NSInteger)pageIndex
             targetSize:(CGSize)targetSize
                  scale:(CGFloat)scale
               cropMode:(K93PDFCropMode)cropMode
                  theme:(K93ThemeMode)theme;

/* Renders arbitrary sub-rect (in upright PDF page coordinates) for pinch-zoom crisp redraw. */
- (UIImage *)renderPage:(NSInteger)pageIndex
               cropRect:(CGRect)cropRect
             targetSize:(CGSize)targetSize
                  scale:(CGFloat)scale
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
     cancelCheck:(BOOL (^)(void))cancelCheck;

/* Background pre-render into strict 2-page LRU cache (< 25 MB budget). */
- (void)prerenderPageAsync:(NSInteger)pageIndex
                targetSize:(CGSize)targetSize
                     scale:(CGFloat)scale
                  cropMode:(K93PDFCropMode)cropMode
                     theme:(K93ThemeMode)theme;

/* Cover thumbnail for library grid/list. */
- (UIImage *)thumbnailForCoverSize:(CGSize)size;

/* Flushes pre-render and crop caches immediately (call on memory warning). */
- (void)clearCache;

@end
