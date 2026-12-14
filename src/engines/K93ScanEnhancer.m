#import "K93ScanEnhancer.h"
#import <Accelerate/Accelerate.h>
#import <pthread.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>

static const size_t kK93ScanScratchPixels = 512U * 512U;
static const size_t kK93ScanScratchBytes  = 512U * 512U * 4U; /* 1.0 MB reusable scratch buffer */

static pthread_mutex_t gK93ScanScratchLock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t *gK93ScanScratchBuffer = NULL;

K93ScanEnhanceConfig K93ScanEnhanceConfigDefault(K93ThemeMode themeMode) {
    K93ScanEnhanceConfig cfg;
    cfg.themeMode = themeMode;
    cfg.scanContrast = 1.0;
    cfg.scanWhiteClip = 255;
    cfg.inkBoldness = K93InkBoldnessOff;
    return cfg;
}

K93ScanEnhanceConfig K93ScanEnhanceConfigFromSettings(K93BookSettings * _Nullable settings) {
    if (!settings) {
        return K93ScanEnhanceConfigDefault(K93ThemeModeDay);
    }
    K93ScanEnhanceConfig cfg;
    cfg.themeMode = settings.themeMode;
    CGFloat contrast = settings.scanContrast;
    if (!isfinite(contrast) || contrast < 1.0) contrast = 1.0;
    if (contrast > 2.0) contrast = 2.0;
    cfg.scanContrast = contrast;

    NSInteger wc = settings.scanWhiteClip;
    if (wc < 200) wc = 200;
    if (wc > 255) wc = 255;
    cfg.scanWhiteClip = wc;

    K93InkBoldnessMode bold = settings.inkBoldness;
    if (bold < K93InkBoldnessOff || bold > K93InkBoldnessStrong) {
        bold = K93InkBoldnessOff;
    }
    cfg.inkBoldness = bold;
    return cfg;
}

BOOL K93ScanEnhanceConfigEqual(K93ScanEnhanceConfig a, K93ScanEnhanceConfig b) {
    return (a.themeMode == b.themeMode &&
            fabs(a.scanContrast - b.scanContrast) < 0.005 &&
            a.scanWhiteClip == b.scanWhiteClip &&
            a.inkBoldness == b.inkBoldness);
}

BOOL K93ScanEnhanceConfigHasScanAdjustments(K93ScanEnhanceConfig cfg) {
    return (cfg.scanContrast > 1.005 ||
            cfg.scanWhiteClip < 255 ||
            cfg.inkBoldness != K93InkBoldnessOff);
}

BOOL K93ScanEnhanceConfigIsNoOp(K93ScanEnhanceConfig cfg) {
    return (cfg.themeMode == K93ThemeModeDay && !K93ScanEnhanceConfigHasScanAdjustments(cfg));
}

static uint8_t k93_clampU8(double v) {
    if (v <= 0.0) return 0;
    if (v >= 255.0) return 255;
    return (uint8_t)llround(v);
}

static BOOL k93_applyErodeInPlaceLocked(uint8_t *pixels,
                                        size_t width,
                                        size_t height,
                                        size_t bytesPerRow,
                                        K93InkBoldnessMode boldness) {
    if (pixels == NULL || width == 0 || height == 0 || width > 8192 || bytesPerRow < width * 4U) {
        return NO;
    }

    /*
     * 3x3 morphological erosion kernels for vImageErode_ARGB8888:
     * result = min(src[y][x] - k[y][x]) + k[center]
     * - Strong: flat 3x3 minimum (full 1px stroke thickening in all 8 directions).
     * - Light: cross-shaped soft minimum (thickens cardinal edges without clogging serifs).
     */
    static const unsigned char kKernelStrong[9] = {
        0, 0, 0,
        0, 0, 0,
        0, 0, 0
    };
    static const unsigned char kKernelLight[9] = {
        0,   200, 0,
        200, 255, 200,
        0,   200, 0
    };
    const unsigned char *kernel = (boldness == K93InkBoldnessStrong) ? kKernelStrong : kKernelLight;

    if (gK93ScanScratchBuffer == NULL) {
        gK93ScanScratchBuffer = (uint8_t *)malloc(kK93ScanScratchBytes);
        if (gK93ScanScratchBuffer == NULL) {
            return NO;
        }
    }

    vImage_Buffer fullSrc;
    fullSrc.data = pixels;
    fullSrc.width = (vImagePixelCount)width;
    fullSrc.height = (vImagePixelCount)height;
    fullSrc.rowBytes = bytesPerRow;

    size_t outRowBytes = width * 4U;

    /* Fast path: entire tile fits inside the 512x512x4 reusable scratch buffer */
    if (width * height <= kK93ScanScratchPixels) {
        vImage_Buffer dst;
        dst.data = gK93ScanScratchBuffer;
        dst.width = (vImagePixelCount)width;
        dst.height = (vImagePixelCount)height;
        dst.rowBytes = outRowBytes;

        vImage_Error err = vImageErode_ARGB8888(&fullSrc, &dst, 0, 0, kernel, 3, 3, kvImageEdgeExtend);
        if (err != kvImageNoError) {
            return NO;
        }

        for (size_t y = 0; y < height; y++) {
            memcpy(pixels + y * bytesPerRow, gK93ScanScratchBuffer + y * outRowBytes, outRowBytes);
        }
        return YES;
    }

    /* Strip path for larger images (e.g. 1x full-page underlays): reserve 1 row for boundary delay */
    size_t maxRows = kK93ScanScratchPixels / width;
    if (maxRows < 2) {
        return NO;
    }
    size_t stripMaxRows = maxRows - 1;
    uint8_t *pendingRow = gK93ScanScratchBuffer + stripMaxRows * outRowBytes;
    BOOL hasPendingRow = NO;
    size_t pendingRowIndex = 0;

    size_t y0 = 0;
    while (y0 < height) {
        size_t stripH = height - y0;
        if (stripH > stripMaxRows) {
            stripH = stripMaxRows;
        }

        vImage_Buffer dst;
        dst.data = gK93ScanScratchBuffer;
        dst.width = (vImagePixelCount)width;
        dst.height = (vImagePixelCount)stripH;
        dst.rowBytes = outRowBytes;

        vImage_Error err = vImageErode_ARGB8888(&fullSrc, &dst, 0, (vImagePixelCount)y0,
                                                kernel, 3, 3, kvImageEdgeExtend);
        if (err != kvImageNoError) {
            if (hasPendingRow) {
                memcpy(pixels + pendingRowIndex * bytesPerRow, pendingRow, outRowBytes);
            }
            return NO;
        }

        /* Now that strip y0 has read original row (y0 - 1), flush delayed eroded row (y0 - 1). */
        if (hasPendingRow) {
            memcpy(pixels + pendingRowIndex * bytesPerRow, pendingRow, outRowBytes);
            hasPendingRow = NO;
        }

        if (y0 + stripH < height) {
            /* Keep original last row of this strip untouched for the next strip's top neighbor. */
            for (size_t r = 0; r + 1 < stripH; r++) {
                memcpy(pixels + (y0 + r) * bytesPerRow, gK93ScanScratchBuffer + r * outRowBytes, outRowBytes);
            }
            memcpy(pendingRow, gK93ScanScratchBuffer + (stripH - 1) * outRowBytes, outRowBytes);
            pendingRowIndex = y0 + stripH - 1;
            hasPendingRow = YES;
        } else {
            for (size_t r = 0; r < stripH; r++) {
                memcpy(pixels + (y0 + r) * bytesPerRow, gK93ScanScratchBuffer + r * outRowBytes, outRowBytes);
            }
        }

        y0 += stripH;
    }

    if (hasPendingRow) {
        memcpy(pixels + pendingRowIndex * bytesPerRow, pendingRow, outRowBytes);
    }
    return YES;
}

@implementation K93ScanEnhancer

+ (void)buildCombinedLUTForConfig:(K93ScanEnhanceConfig)config
                             outR:(uint8_t *)lutR
                             outG:(uint8_t *)lutG
                             outB:(uint8_t *)lutB {
    double contrast = (double)config.scanContrast;
    if (!isfinite(contrast) || contrast < 1.0) contrast = 1.0;
    if (contrast > 2.0) contrast = 2.0;

    NSInteger whiteClip = config.scanWhiteClip;
    if (whiteClip < 200) whiteClip = 200;
    if (whiteClip > 255) whiteClip = 255;
    double invClip = 1.0 / (double)whiteClip;

    for (int i = 0; i < 256; i++) {
        /* 1. White-clip dewatermark: values >= whiteClip snap cleanly to 1.0 paper white */
        double v = (double)i * invClip;
        if (v > 1.0) v = 1.0;

        /* 2. Scan contrast around mid-tone 0.5 */
        if (contrast > 1.0001) {
            v = (v - 0.5) * contrast + 0.5;
            if (v < 0.0) v = 0.0;
            if (v > 1.0) v = 1.0;
        }

        /* 3. Active Theme palette mapping folded into the exact same 256-byte LUT */
        double r = 0.0, g = 0.0, b = 0.0;
        switch (config.themeMode) {
            case K93ThemeModeSepia:
                /* Warm paper tint matching Sepia palette RGB(246, 234, 206) */
                r = v * 246.0;
                g = v * 234.0;
                b = v * 206.0;
                break;

            case K93ThemeModeEInk: {
                /* High-contrast matte E-Ink curve */
                double e = (v * 255.0 - 20.0) / 215.0;
                if (e < 0.0) e = 0.0;
                if (e > 1.0) e = 1.0;
                r = e * 242.0;
                g = e * 240.0;
                b = e * 234.0;
                break;
            }

            case K93ThemeModeNight: {
                /* Night IPS Slate: white paper -> #16181C (22,24,28), black ink -> #D8DADA */
                double inv = 1.0 - v;
                r = 22.0 + inv * 194.0;
                g = 24.0 + inv * 194.0;
                b = 28.0 + inv * 190.0;
                break;
            }

            case K93ThemeModeWarmNight: {
                /* Warm Night: white paper -> #181715 (24,23,21), black ink -> #D4CBBF */
                double inv = 1.0 - v;
                r = 24.0 + inv * 188.0;
                g = 23.0 + inv * 180.0;
                b = 21.0 + inv * 168.0;
                break;
            }

            case K93ThemeModeDay:
            default:
                r = v * 255.0;
                g = v * 255.0;
                b = v * 255.0;
                break;
        }

        lutR[i] = k93_clampU8(r);
        lutG[i] = k93_clampU8(g);
        lutB[i] = k93_clampU8(b);
    }
}

+ (BOOL)enhancePixels:(uint8_t *)pixels
                width:(size_t)width
               height:(size_t)height
          bytesPerRow:(size_t)bytesPerRow
               layout:(K93PixelLayout)layout
               config:(K93ScanEnhanceConfig)config {
    if (pixels == NULL || width == 0 || height == 0 || bytesPerRow < width * 4U) {
        return NO;
    }
    if (K93ScanEnhanceConfigIsNoOp(config)) {
        return YES;
    }

    /*
     * Step 1: Optional Ink Boldness erosion strictly BEFORE Night LUT inversion so dark ink
     * strokes expand in paper-white space rather than shrinking after inversion.
     */
    if (config.inkBoldness != K93InkBoldnessOff) {
        pthread_mutex_lock(&gK93ScanScratchLock);
        BOOL erodeOK = k93_applyErodeInPlaceLocked(pixels, width, height, bytesPerRow, config.inkBoldness);
        pthread_mutex_unlock(&gK93ScanScratchLock);
        if (!erodeOK) {
            return NO;
        }
    }

    /* Step 2: Single zero-allocation in-place vImage LUT folding contrast + white-clip + theme */
    uint8_t lutR[256], lutG[256], lutB[256];
    [self buildCombinedLUTForConfig:config outR:lutR outG:lutG outB:lutB];

    const Pixel_8 *t0 = NULL;
    const Pixel_8 *t1 = NULL;
    const Pixel_8 *t2 = NULL;
    const Pixel_8 *t3 = NULL;

    switch (layout) {
        case K93PixelLayoutRGBA:
            t0 = lutR; t1 = lutG; t2 = lutB; t3 = NULL;
            break;
        case K93PixelLayoutBGRA:
            t0 = lutB; t1 = lutG; t2 = lutR; t3 = NULL;
            break;
        case K93PixelLayoutARGB:
            t0 = NULL; t1 = lutR; t2 = lutG; t3 = lutB;
            break;
        case K93PixelLayoutABGR:
            t0 = NULL; t1 = lutB; t2 = lutG; t3 = lutR;
            break;
    }

    vImage_Buffer buf;
    buf.data = pixels;
    buf.width = (vImagePixelCount)width;
    buf.height = (vImagePixelCount)height;
    buf.rowBytes = bytesPerRow;

    vImage_Error err = vImageTableLookUp_ARGB8888(&buf, &buf, t0, t1, t2, t3, kvImageNoFlags);
    return (err == kvImageNoError);
}

+ (BOOL)enhanceBitmapContext:(CGContextRef)ctx config:(K93ScanEnhanceConfig)config {
    if (ctx == NULL) {
        return NO;
    }
    if (K93ScanEnhanceConfigIsNoOp(config)) {
        return YES;
    }

    void *data = CGBitmapContextGetData(ctx);
    if (data == NULL) {
        return NO;
    }
    size_t bpc = CGBitmapContextGetBitsPerComponent(ctx);
    size_t bpp = CGBitmapContextGetBitsPerPixel(ctx);
    size_t width = CGBitmapContextGetWidth(ctx);
    size_t height = CGBitmapContextGetHeight(ctx);
    size_t bytesPerRow = CGBitmapContextGetBytesPerRow(ctx);
    if (bpc != 8 || bpp != 32 || width == 0 || height == 0 || bytesPerRow < width * 4U) {
        return NO;
    }

    CGBitmapInfo info = CGBitmapContextGetBitmapInfo(ctx);
    CGImageAlphaInfo alphaInfo = (CGImageAlphaInfo)(info & kCGBitmapAlphaInfoMask);
    CGBitmapInfo byteOrder = (info & kCGBitmapByteOrderMask);
    BOOL isLittle = (byteOrder == kCGBitmapByteOrder32Little);
    BOOL alphaFirst = (alphaInfo == kCGImageAlphaPremultipliedFirst ||
                       alphaInfo == kCGImageAlphaFirst ||
                       alphaInfo == kCGImageAlphaNoneSkipFirst);

    K93PixelLayout layout;
    if (isLittle) {
        /* 32Little: alphaFirst => [B,G,R,A], alphaLast => [A,B,G,R] */
        layout = alphaFirst ? K93PixelLayoutBGRA : K93PixelLayoutABGR;
    } else {
        /* 32Big / default: alphaFirst => [A,R,G,B], alphaLast => [R,G,B,A] */
        layout = alphaFirst ? K93PixelLayoutARGB : K93PixelLayoutRGBA;
    }

    return [self enhancePixels:(uint8_t *)data
                         width:width
                        height:height
                   bytesPerRow:bytesPerRow
                        layout:layout
                        config:config];
}

+ (void)applyThemeFallbackToContext:(CGContextRef)ctx
                               rect:(CGRect)rect
                              theme:(K93ThemeMode)theme {
    if (ctx == NULL || theme == K93ThemeModeDay || CGRectIsEmpty(rect)) {
        return;
    }
    CGContextSaveGState(ctx);
    if (theme == K93ThemeModeNight) {
        CGContextSetBlendMode(ctx, kCGBlendModeDifference);
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
        CGContextFillRect(ctx, rect);

        CGContextSetBlendMode(ctx, kCGBlendModeMultiply);
        CGContextSetRGBFillColor(ctx, 194.0 / 255.0, 194.0 / 255.0, 190.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);

        CGContextSetBlendMode(ctx, kCGBlendModePlusLighter);
        CGContextSetRGBFillColor(ctx, 22.0 / 255.0, 24.0 / 255.0, 28.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);
    } else if (theme == K93ThemeModeWarmNight) {
        CGContextSetBlendMode(ctx, kCGBlendModeDifference);
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
        CGContextFillRect(ctx, rect);

        CGContextSetBlendMode(ctx, kCGBlendModeMultiply);
        CGContextSetRGBFillColor(ctx, 188.0 / 255.0, 180.0 / 255.0, 168.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);

        CGContextSetBlendMode(ctx, kCGBlendModePlusLighter);
        CGContextSetRGBFillColor(ctx, 24.0 / 255.0, 23.0 / 255.0, 21.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);
    } else if (theme == K93ThemeModeSepia) {
        CGContextSetBlendMode(ctx, kCGBlendModeMultiply);
        CGContextSetRGBFillColor(ctx, 246.0 / 255.0, 234.0 / 255.0, 206.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);
    } else if (theme == K93ThemeModeEInk) {
        CGContextSetBlendMode(ctx, kCGBlendModeColor);
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
        CGContextFillRect(ctx, rect);

        CGContextSetBlendMode(ctx, kCGBlendModeColorBurn);
        CGContextSetRGBFillColor(ctx, 235.0 / 255.0, 235.0 / 255.0, 235.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);

        CGContextSetBlendMode(ctx, kCGBlendModeColorDodge);
        CGContextSetRGBFillColor(ctx, 20.0 / 235.0, 20.0 / 235.0, 20.0 / 235.0, 1.0);
        CGContextFillRect(ctx, rect);
    }
    CGContextRestoreGState(ctx);
}

+ (void)releaseScratchBuffers {
    pthread_mutex_lock(&gK93ScanScratchLock);
    if (gK93ScanScratchBuffer != NULL) {
        free(gK93ScanScratchBuffer);
        gK93ScanScratchBuffer = NULL;
    }
    pthread_mutex_unlock(&gK93ScanScratchLock);
}

+ (size_t)allocatedScratchBytes {
    pthread_mutex_lock(&gK93ScanScratchLock);
    size_t sz = (gK93ScanScratchBuffer != NULL) ? kK93ScanScratchBytes : 0;
    pthread_mutex_unlock(&gK93ScanScratchLock);
    return sz;
}

@end
