#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import "K93PDFDocument.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * Hardware-accelerated CATiledLayer vector PDF view for iOS 8.4.1 (iPad 2, 512 MB RAM).
 * - +layerClass returns [CATiledLayer class]
 * - levelsOfDetail = 4, levelsOfDetailBias = 3 (crisp vector tiles from 1.0x up to 8.0x)
 * - tileSize = 512x512 px, contentsScale = [UIScreen mainScreen].scale
 * - Thread-safe CGPDFDocument/CGPDFPage lifetime & teardown guarding
 * - Preserves Smart Auto-Margin-Crop, Odd/Even Crop, and Day/Sepia/E-Ink/Night themes
 */
@interface K93TiledPDFView : UIView

@property (nonatomic, readonly, strong, nullable) K93PDFDocument *pdfDocument;
@property (nonatomic, readonly, assign) NSInteger pageIndex;
@property (nonatomic, readonly, assign) CGRect cropRect;
@property (nonatomic, readonly, assign) K93ThemeMode themeMode;
@property (nonatomic, readonly, assign) K93ScanEnhanceConfig enhanceConfig;

- (instancetype)initWithFrame:(CGRect)frame
                     document:(K93PDFDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme;

- (instancetype)initWithFrame:(CGRect)frame
                     document:(K93PDFDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig;

/* Updates document/page/crop/theme atomically and cancels any stale in-flight tile renders. */
- (void)configureWithDocument:(nullable K93PDFDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme;

- (void)configureWithDocument:(nullable K93PDFDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig;

/* Cancels in-flight CATiledLayer draws and detaches layer delegate safely prior to removal/dealloc. */
- (void)invalidate;

/*
 * Self-test helper: verifies CATiledLayer setup, renders a 4x zoomed 512x512 vector tile of a
 * PDF page via the exact CATiledLayer drawLayer:inContext: pipeline (Day + Night + Sepia), and
 * measures high-frequency edge contrast / Laplacian sharpness vs a 1x upscaled baseline.
 */
+ (BOOL)runSharpZoomSelfTestForPDFAtPath:(NSString *)path log:(nullable NSMutableString *)log;

@end

NS_ASSUME_NONNULL_END
