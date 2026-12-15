#import "K93GlassAssetFactory.h"
#import "K93MemoryCoordinator.h"
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>

typedef NS_ENUM(NSInteger, K93GlassTemplateKind) {
    K93GlassTemplateCapsule   = 0,
    K93GlassTemplateCircle    = 1,
    K93GlassTemplateActiveTab = 2,
    K93GlassTemplateSheet     = 3,
    K93GlassTemplatePopover   = 4,
    K93GlassTemplateCount     = 5
};

static NSLock *gK93GlassCacheLock = nil;
static BOOL gK93GlassHasCachedTheme = NO;
static K93ThemeMode gK93GlassCachedMode = K93ThemeModeDay;
static BOOL gK93GlassCachedSolidMode = NO;
static UIImage *gK93GlassCache[K93GlassTemplateCount];

static void k93_glassInstallObserversOnce(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gK93GlassCacheLock = [[NSLock alloc] init];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:K93ThemeDidChangeNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            (void)note;
            [K93GlassAssetFactory clearCache];
        }];
        [nc addObserverForName:UIAccessibilityReduceTransparencyStatusDidChangeNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            (void)note;
            [K93GlassAssetFactory clearCache];
        }];
        [nc addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            (void)note;
            [K93GlassAssetFactory clearCache];
        }];
        [nc addObserverForName:K93MemoryCoordinatorDidTriggerTierNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            NSNumber *tierNum = note.userInfo[K93MemoryCoordinatorTierKey];
            if (tierNum.integerValue >= K93MemoryTier2) {
                [K93GlassAssetFactory clearCache];
            }
        }];
    });
}

static NSUInteger k93_imagePixelBytes(UIImage *image) {
    if (!image || !image.CGImage) return 0;
    CGImageRef cg = image.CGImage;
    return CGImageGetBytesPerRow(cg) * CGImageGetHeight(cg);
}

static UIImage *k93_bakeActiveTabPill(K93Theme *theme, BOOL solidMode) {
    const size_t w = 40;
    const size_t h = 36;
    const CGFloat wf = (CGFloat)w;
    const CGFloat hf = (CGFloat)h;
    const CGFloat r = 18.0f;
    const size_t rowBytes = w * 4; /* 160 B, 16-byte aligned */

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo bi = (CGBitmapInfo)(kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, rowBytes, cs, bi);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        return [[UIImage alloc] init];
    }

    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);
    CGContextTranslateCTM(ctx, 0.0f, hf);
    CGContextScaleCTM(ctx, 1.0f, -1.0f);

    UIGraphicsPushContext(ctx);
    CGRect outerRect = CGRectMake(0.5f, 0.5f, wf - 1.0f, hf - 1.0f);
    UIBezierPath *outerPath = [UIBezierPath bezierPathWithRoundedRect:outerRect cornerRadius:r - 0.5f];
    [theme.activePillFillColor setFill];
    [outerPath fill];

    if (solidMode || theme.isEInk) {
        [[theme.outerBorderColor colorWithAlphaComponent:theme.isEInk ? 0.50f : 0.25f] setStroke];
        outerPath.lineWidth = 1.0f;
        [outerPath stroke];
    }
    UIGraphicsPopContext();

    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    UIImage *raw = cgImg ? [UIImage imageWithCGImage:cgImg scale:1.0f orientation:UIImageOrientationUp] : [[UIImage alloc] init];
    if (cgImg) CGImageRelease(cgImg);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    const CGFloat capX = MIN(r, floorf(((float)wf - 2.0f) * 0.5f));
    const CGFloat capY = MIN(r, floorf(((float)hf - 2.0f) * 0.5f));
    UIEdgeInsets caps = UIEdgeInsetsMake(capY, capX, capY, capX);
    return [raw resizableImageWithCapInsets:caps resizingMode:UIImageResizingModeStretch];
}

@implementation K93GlassAssetFactory

+ (BOOL)isUsingOpaqueFallbackForTheme:(K93Theme *)theme {
    return UIAccessibilityIsReduceTransparencyEnabled() || (theme != nil && theme.isEInk);
}

+ (UIImage *)bakedGlassImageWithTheme:(K93Theme *)theme
                                 size:(CGSize)size
                         cornerRadius:(CGFloat)radius
                              isSheet:(BOOL)isSheet {
    return [self bakedGlassImageWithTheme:theme
                                     size:size
                             cornerRadius:radius
                                  isSheet:isSheet
                              forceOpaque:NO];
}

+ (UIImage *)bakedGlassImageWithTheme:(K93Theme *)theme
                                 size:(CGSize)size
                         cornerRadius:(CGFloat)radius
                              isSheet:(BOOL)isSheet
                          forceOpaque:(BOOL)forceOpaque {
    K93Theme *resolved = theme ?: [K93Theme currentGlobalTheme];
    const BOOL solidMode = forceOpaque || resolved.isEInk || UIAccessibilityIsReduceTransparencyEnabled();
    const CGFloat w = MAX(8.0f, floorf((float)size.width));
    const CGFloat h = MAX(8.0f, floorf((float)size.height));
    const CGFloat r = MAX(2.0f, floorf((float)radius));
    const size_t wi = (size_t)w;
    const size_t hi = (size_t)h;
    const size_t rowBytes = wi * 4;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo bi = (CGBitmapInfo)(kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    CGContextRef ctx = CGBitmapContextCreate(NULL, wi, hi, 8, rowBytes, cs, bi);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        return [[UIImage alloc] init];
    }

    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    /* Map CoreGraphics bottom-left CTM to UIKit top-left origin so specular top sits at y=0. */
    CGContextTranslateCTM(ctx, 0.0f, h);
    CGContextScaleCTM(ctx, 1.0f, -1.0f);
    UIGraphicsPushContext(ctx);

    /* 1px outer border aligned cleanly to physical pixel center (x+0.5, y+0.5) */
    CGRect outerRect = CGRectMake(0.5f, 0.5f, w - 1.0f, h - 1.0f);
    UIBezierPath *outerPath = [UIBezierPath bezierPathWithRoundedRect:outerRect cornerRadius:MAX(1.0f, r - 0.5f)];

    /* 1. Base translucent fill (or opaque Reduce Transparency / E-Ink surface) */
    UIColor *fillColor = solidMode ? resolved.reduceTransparencyFillColor
                                   : (isSheet ? resolved.sheetFillColor : resolved.capsuleFillColor);
    [fillColor setFill];
    [outerPath fill];

    if (!solidMode) {
        /* 2. Subtle vertical glass luminosity gradient (upper light catch -> lower depth) */
        CGContextSaveGState(ctx);
        [outerPath addClip];

        UIColor *topGradColor = [resolved.specularTopColor colorWithAlphaComponent:resolved.isDark ? 0.08f : 0.22f];
        UIColor *midGradColor = [UIColor clearColor];
        UIColor *botGradColor = [resolved.outerBorderColor colorWithAlphaComponent:resolved.isDark ? 0.14f : 0.04f];
        NSArray *colors = @[
            (__bridge id)topGradColor.CGColor,
            (__bridge id)midGradColor.CGColor,
            (__bridge id)botGradColor.CGColor
        ];
        const CGFloat locs[3] = { 0.0f, 0.45f, 1.0f };
        CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locs);
        if (grad) {
            CGContextDrawLinearGradient(ctx, grad, CGPointMake(0.0f, 0.0f), CGPointMake(0.0f, h), 0);
            CGGradientRelease(grad);
        }

        /* 3. Uneven 1px directional specular bevel (bright top arc, quiet sides, soft bottom rebound) */
        CGRect innerRect = CGRectMake(1.5f, 1.5f, w - 3.0f, h - 3.0f);
        UIBezierPath *innerPath = [UIBezierPath bezierPathWithRoundedRect:innerRect
                                                             cornerRadius:MAX(1.0f, r - 1.5f)];
        innerPath.lineWidth = 1.0f;

        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx, CGRectMake(0.0f, 0.0f, w, ceilf((float)h * 0.42f)));
        [resolved.specularTopColor setStroke];
        [innerPath stroke];
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx, CGRectMake(0.0f, floorf((float)h * 0.68f), w, h));
        [resolved.specularBottomColor setStroke];
        [innerPath stroke];
        CGContextRestoreGState(ctx);

        CGContextRestoreGState(ctx);
    }

    /* 4. Crisp 1px darker perimeter separation border */
    [resolved.outerBorderColor setStroke];
    outerPath.lineWidth = 1.0f;
    [outerPath stroke];

    UIGraphicsPopContext();

    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    UIImage *raw = cgImg ? [UIImage imageWithCGImage:cgImg scale:1.0f orientation:UIImageOrientationUp] : [[UIImage alloc] init];
    if (cgImg) CGImageRelease(cgImg);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    const CGFloat capX = MIN(r, floorf(((float)w - 2.0f) * 0.5f));
    const CGFloat capY = MIN(r, floorf(((float)h - 2.0f) * 0.5f));
    UIEdgeInsets caps = UIEdgeInsetsMake(capY, capX, capY, capX);
    return [raw resizableImageWithCapInsets:caps resizingMode:UIImageResizingModeStretch];
}

+ (UIImage *)cachedTemplate:(K93GlassTemplateKind)kind forTheme:(K93Theme *)theme {
    k93_glassInstallObserversOnce();
    K93Theme *resolved = theme ?: [K93Theme currentGlobalTheme];
    BOOL solidMode = [self isUsingOpaqueFallbackForTheme:resolved];

    [gK93GlassCacheLock lock];
    if (!gK93GlassHasCachedTheme ||
        gK93GlassCachedMode != resolved.mode ||
        gK93GlassCachedSolidMode != solidMode) {
        for (NSInteger i = 0; i < K93GlassTemplateCount; i++) {
            gK93GlassCache[i] = nil;
        }
        gK93GlassHasCachedTheme = YES;
        gK93GlassCachedMode = resolved.mode;
        gK93GlassCachedSolidMode = solidMode;
    }
    UIImage *hit = gK93GlassCache[kind];
    [gK93GlassCacheLock unlock];

    if (hit) return hit;

    UIImage *baked = nil;
    switch (kind) {
        case K93GlassTemplateCapsule:
            baked = [self bakedGlassImageWithTheme:resolved size:CGSizeMake(48.0f, 44.0f) cornerRadius:22.0f isSheet:NO forceOpaque:solidMode];
            break;
        case K93GlassTemplateCircle:
            baked = [self bakedGlassImageWithTheme:resolved size:CGSizeMake(44.0f, 44.0f) cornerRadius:22.0f isSheet:NO forceOpaque:solidMode];
            break;
        case K93GlassTemplateActiveTab:
            baked = k93_bakeActiveTabPill(resolved, solidMode);
            break;
        case K93GlassTemplateSheet:
            baked = [self bakedGlassImageWithTheme:resolved size:CGSizeMake(36.0f, 36.0f) cornerRadius:18.0f isSheet:YES forceOpaque:solidMode];
            break;
        case K93GlassTemplatePopover:
            baked = [self bakedGlassImageWithTheme:resolved size:CGSizeMake(36.0f, 36.0f) cornerRadius:16.0f isSheet:YES forceOpaque:solidMode];
            break;
        default:
            baked = [[UIImage alloc] init];
            break;
    }

    [gK93GlassCacheLock lock];
    if (gK93GlassHasCachedTheme &&
        gK93GlassCachedMode == resolved.mode &&
        gK93GlassCachedSolidMode == solidMode) {
        gK93GlassCache[kind] = baked;
    }
    [gK93GlassCacheLock unlock];

    return baked;
}

+ (UIImage *)capsulePillImageForTheme:(K93Theme *)theme {
    return [self cachedTemplate:K93GlassTemplateCapsule forTheme:theme];
}

+ (UIImage *)circleButtonImageForTheme:(K93Theme *)theme {
    return [self cachedTemplate:K93GlassTemplateCircle forTheme:theme];
}

+ (UIImage *)activeTabPillImageForTheme:(K93Theme *)theme {
    return [self cachedTemplate:K93GlassTemplateActiveTab forTheme:theme];
}

+ (UIImage *)sheetCardImageForTheme:(K93Theme *)theme {
    return [self cachedTemplate:K93GlassTemplateSheet forTheme:theme];
}

+ (UIImage *)popoverCardImageForTheme:(K93Theme *)theme {
    return [self cachedTemplate:K93GlassTemplatePopover forTheme:theme];
}

+ (void)prebakeAssetsForTheme:(K93Theme *)theme {
    K93Theme *resolved = theme ?: [K93Theme currentGlobalTheme];
    (void)[self capsulePillImageForTheme:resolved];
    (void)[self circleButtonImageForTheme:resolved];
    (void)[self activeTabPillImageForTheme:resolved];
    (void)[self sheetCardImageForTheme:resolved];
    (void)[self popoverCardImageForTheme:resolved];
}

+ (void)clearCache {
    k93_glassInstallObserversOnce();
    [gK93GlassCacheLock lock];
    for (NSInteger i = 0; i < K93GlassTemplateCount; i++) {
        gK93GlassCache[i] = nil;
    }
    gK93GlassHasCachedTheme = NO;
    [gK93GlassCacheLock unlock];
}

+ (NSUInteger)totalCachedBytes {
    k93_glassInstallObserversOnce();
    NSUInteger total = 0;
    [gK93GlassCacheLock lock];
    for (NSInteger i = 0; i < K93GlassTemplateCount; i++) {
        total += k93_imagePixelBytes(gK93GlassCache[i]);
    }
    [gK93GlassCacheLock unlock];
    return total;
}

@end
