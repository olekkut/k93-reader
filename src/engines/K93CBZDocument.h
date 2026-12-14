#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>

/*
 * Native CBZ (ZIP comic/manga archive) engine powered by miniz + ImageIO.
 * - Filters image entries (.jpg/.jpeg/.png/.gif/.bmp/.webp) ignoring __MACOSX/ and dotfiles
 * - Natural numeric sorting via k93_natural_compare_ci (page2.jpg < page10.jpg)
 * - Strict CGImageSourceCreateThumbnailAtIndex downsampling to exact target pixel size
 *   (never decodes raw 20 MP bitmaps into 512 MB iPad 2 RAM!)
 * - Optional smart auto-crop margin trimming
 * - Strict 1-page background pre-decode cache (< 20 MB budget)
 */
@interface K93CBZDocument : NSObject

@property (nonatomic, readonly, copy) NSString *filePath;
@property (nonatomic, readonly) NSInteger pageCount;
@property (nonatomic, readonly, copy) NSArray<NSString *> *entryNames;

- (instancetype)initWithFilePath:(NSString *)filePath;

/* Returns compressed image bytes from the ZIP archive for 0-based pageIndex. */
- (NSData *)rawImageDataForPage:(NSInteger)pageIndex;

/*
 * Decodes and downsamples pageIndex to fit within targetPixelSize using ImageIO thumbnailing.
 * If autoCrop is YES, trims uniform outer borders before returning.
 */
- (UIImage *)imageForPage:(NSInteger)pageIndex
          targetPixelSize:(CGSize)targetPixelSize
                 autoCrop:(BOOL)autoCrop;

/*
 * Decodes pageIndex at higher resolution for zoomed viewing (> 1.5x) via ImageIO without
 * exceeding 512 MB iPad 2 RAM budget (hard-capped by maxDimension & total pixel budget,
 * never upscaling past native size, and bypassing the 1-page pre-decode cache).
 */
- (UIImage *)fullResImageForPage:(NSInteger)pageIndex
                 targetPixelSize:(CGSize)targetPixelSize
                    maxDimension:(CGFloat)maxDimension
                        autoCrop:(BOOL)autoCrop;

/* Background pre-decodes a single upcoming page into a strict 1-page cache (< 20 MB budget). */
- (void)predecodePageAsync:(NSInteger)pageIndex
           targetPixelSize:(CGSize)targetPixelSize
                  autoCrop:(BOOL)autoCrop;

/* Cover thumbnail (first page) for library grid/list. */
- (UIImage *)thumbnailForCoverSize:(CGSize)size;

/* Flushes 1-page pre-decode cache immediately (call on memory warning). */
- (void)clearCache;

@end
