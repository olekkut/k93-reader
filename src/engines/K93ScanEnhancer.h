#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93PixelLayout) {
    K93PixelLayoutRGBA = 0, /* [R, G, B, A] PremultipliedLast + ByteOrder32Big */
    K93PixelLayoutBGRA = 1, /* [B, G, R, A] PremultipliedFirst + ByteOrder32Little */
    K93PixelLayoutARGB = 2, /* [A, R, G, B] PremultipliedFirst + ByteOrder32Big */
    K93PixelLayoutABGR = 3  /* [A, B, G, R] PremultipliedLast + ByteOrder32Little */
};

typedef struct {
    K93ThemeMode themeMode;
    CGFloat scanContrast;           /* 1.0 .. 2.0 (default 1.0) */
    NSInteger scanWhiteClip;        /* 200 .. 255 (default 255 = off) */
    K93InkBoldnessMode inkBoldness; /* Off=0, Light=1, Strong=2 */
} K93ScanEnhanceConfig;

FOUNDATION_EXPORT K93ScanEnhanceConfig K93ScanEnhanceConfigDefault(K93ThemeMode themeMode);
FOUNDATION_EXPORT K93ScanEnhanceConfig K93ScanEnhanceConfigFromSettings(K93BookSettings * _Nullable settings);
FOUNDATION_EXPORT BOOL K93ScanEnhanceConfigEqual(K93ScanEnhanceConfig a, K93ScanEnhanceConfig b);
FOUNDATION_EXPORT BOOL K93ScanEnhanceConfigHasScanAdjustments(K93ScanEnhanceConfig cfg);
FOUNDATION_EXPORT BOOL K93ScanEnhanceConfigIsNoOp(K93ScanEnhanceConfig cfg);

/*
 * ARMv7 NEON Accelerate/vImage scan enhancement pipeline (iOS 5.0+ safe):
 * 1. Optional 3x3 morphological erosion (vImageErode_ARGB8888) for Ink Boldness (Off/Light/Strong)
 *    strictly BEFORE Night LUT inversion, using one reusable locked 512x512x4 (1.0 MB) scratch buffer.
 * 2. Combined 256-byte zero-allocation LUT (vImageTableLookUp_ARGB8888) folding scanContrast (1.0..2.0),
 *    scanWhiteClip (200..255), and active Theme palette (Day/Sepia/E-Ink/Night/WarmNight) in ONE
 *    in-place pass.
 */
@interface K93ScanEnhancer : NSObject

/* Computes the combined 256-entry RGB lookup tables for the given enhancement config. */
+ (void)buildCombinedLUTForConfig:(K93ScanEnhanceConfig)config
                             outR:(uint8_t *)lutR
                             outG:(uint8_t *)lutG
                             outB:(uint8_t *)lutB;

/*
 * Applies optional Ink Boldness erosion (before LUT inversion) and the combined vImage LUT
 * directly in-place on a 32-bit pixel buffer.
 */
+ (BOOL)enhancePixels:(uint8_t *)pixels
                width:(size_t)width
               height:(size_t)height
          bytesPerRow:(size_t)bytesPerRow
               layout:(K93PixelLayout)layout
               config:(K93ScanEnhanceConfig)config;

/*
 * Applies enhancement directly in-place on a 32-bit CGBitmapContext when backing pixel data
 * is accessible via CGBitmapContextGetData(). Returns NO if ctx is not a 32-bit bitmap context.
 */
+ (BOOL)enhanceBitmapContext:(CGContextRef)ctx config:(K93ScanEnhanceConfig)config;

/*
 * Fallback CoreGraphics blend-mode theme application for non-bitmap CGContexts (handles all 5 themes).
 */
+ (void)applyThemeFallbackToContext:(CGContextRef)ctx
                               rect:(CGRect)rect
                              theme:(K93ThemeMode)theme;

/* Immediately frees the single reusable 512x512x4 (1.0 MB) erosion scratch buffer. */
+ (void)releaseScratchBuffers;

/* Returns currently allocated scratch buffer size in bytes (0 or 1048576). */
+ (size_t)allocatedScratchBytes;

@end

NS_ASSUME_NONNULL_END
