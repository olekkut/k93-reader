#import "K93FrostedBackdrop.h"
#import <Accelerate/Accelerate.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <stdlib.h>

@implementation K93FrostedBackdrop

+ (BOOL)isBypassedForTheme:(nullable K93Theme *)theme {
    return UIAccessibilityIsReduceTransparencyEnabled() || (theme != nil && theme.isEInk);
}

+ (nullable UIImage *)captureFrostedBackdropFromView:(nullable UIView *)hostView
                                               theme:(nullable K93Theme *)theme {
    if ([self isBypassedForTheme:theme] || !hostView) {
        return nil;
    }
    return [self captureFrostedBackdropFromView:hostView tintColor:theme.frostedBackdropTintColor];
}

+ (nullable UIImage *)captureFrostedBackdropFromView:(nullable UIView *)hostView
                                           tintColor:(nullable UIColor *)tintColor {
    if (UIAccessibilityIsReduceTransparencyEnabled() || !hostView) {
        return nil;
    }

    const CGSize boundsSize = hostView.bounds.size;
    const size_t w = (size_t)floorf((float)boundsSize.width * 0.25f);
    const size_t h = (size_t)floorf((float)boundsSize.height * 0.25f);
    if (w < 16 || h < 16) {
        return nil;
    }

    const size_t rowBytes = ((w * 4 + 15) & ~((size_t)15)); /* 16-byte NEON aligned */
    const size_t bufBytes = rowBytes * h;                   /* 192.0 KB at 256x192 or 192x256 */
    void *bufA = calloc(1, bufBytes);
    void *bufB = malloc(bufBytes);
    if (!bufA || !bufB) {
        free(bufA);
        free(bufB);
        return nil;
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo bi = (CGBitmapInfo)(kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    CGContextRef ctx = CGBitmapContextCreate(bufA, w, h, 8, rowBytes, cs, bi);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        free(bufA);
        free(bufB);
        return nil;
    }

    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);

    /* Map CoreGraphics bottom-left CTM to UIKit top-left origin for drawViewHierarchyInRect: */
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, 0.0f, (CGFloat)h);
    CGContextScaleCTM(ctx, 1.0f, -1.0f);
    UIGraphicsPushContext(ctx);
    BOOL captured = [hostView drawViewHierarchyInRect:CGRectMake(0.0f, 0.0f, (CGFloat)w, (CGFloat)h)
                                   afterScreenUpdates:NO];
    if (!captured && hostView.window == nil && boundsSize.width > 0.0f && boundsSize.height > 0.0f) {
        /* Headless/unattached self-test view fallback */
        CGContextScaleCTM(ctx, (CGFloat)w / boundsSize.width, (CGFloat)h / boundsSize.height);
        [hostView.layer renderInContext:ctx];
    }
    UIGraphicsPopContext();
    CGContextRestoreGState(ctx);

    /* 3-pass NEON 9x9 box blur approximates 16pt 1x Gaussian */
    const uint32_t kSize = 9;
    vImage_Buffer vA = { bufA, (vImagePixelCount)h, (vImagePixelCount)w, rowBytes };
    vImage_Buffer vB = { bufB, (vImagePixelCount)h, (vImagePixelCount)w, rowBytes };

    vImage_Error tempSize = vImageBoxConvolve_ARGB8888(
        &vA, &vB, NULL, 0, 0, kSize, kSize, NULL,
        kvImageEdgeExtend | kvImageGetTempBufferSize);
    void *tempBuf = (tempSize > 0) ? malloc((size_t)tempSize) : NULL;

    vImageBoxConvolve_ARGB8888(&vA, &vB, tempBuf, 0, 0, kSize, kSize, NULL, kvImageEdgeExtend);
    vImageBoxConvolve_ARGB8888(&vB, &vA, tempBuf, 0, 0, kSize, kSize, NULL, kvImageEdgeExtend);
    vImageBoxConvolve_ARGB8888(&vA, &vB, tempBuf, 0, 0, kSize, kSize, NULL, kvImageEdgeExtend);
    free(tempBuf);

    /* Apply subtle theme luminosity veil directly into bufB before creating immutable CGImage */
    CGContextRef outCtx = CGBitmapContextCreate(bufB, w, h, 8, rowBytes, cs, bi);
    UIImage *frosted = nil;
    if (outCtx) {
        if (tintColor) {
            CGContextSetFillColorWithColor(outCtx, tintColor.CGColor);
            CGContextFillRect(outCtx, CGRectMake(0.0f, 0.0f, (CGFloat)w, (CGFloat)h));
        }
        CGImageRef cgImg = CGBitmapContextCreateImage(outCtx);
        if (cgImg) {
            frosted = [UIImage imageWithCGImage:cgImg scale:1.0f orientation:UIImageOrientationUp];
            CGImageRelease(cgImg);
        }
        CGContextRelease(outCtx);
    }

    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    free(bufA);
    free(bufB);
    return frosted;
}

+ (NSUInteger)estimatedBytesForImage:(nullable UIImage *)image {
    if (!image || !image.CGImage) return 0;
    CGImageRef cg = image.CGImage;
    return CGImageGetBytesPerRow(cg) * CGImageGetHeight(cg);
}

@end
