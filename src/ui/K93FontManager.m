#import "K93FontManager.h"
#import <math.h>

NSString * const K93FontFamilyLiterata         = @"Literata";
NSString * const K93FontFamilyAtkinson         = @"Atkinson Hyperlegible Next";
NSString * const K93FontFamilyFallbackSerif    = @"Georgia";
NSString * const K93FontFamilyCyrillicFallback = @"Verdana";

static const CFIndex kK93MaxCachedFonts = 32;

void K93Configure132PPICoreTextContext(CGContextRef _Nullable ctx, BOOL isLightTheme) {
    if (ctx == NULL) {
        return;
    }
    CGContextSetShouldAntialias(ctx, true);
    CGContextSetAllowsFontSmoothing(ctx, true);
    CGContextSetShouldSmoothFonts(ctx, isLightTheme ? true : false);
    CGContextSetAllowsFontSubpixelPositioning(ctx, false);
    CGContextSetShouldSubpixelPositionFonts(ctx, false);
    CGContextSetAllowsFontSubpixelQuantization(ctx, true);
}

CGFloat K93SnappedLineHeight(CGFloat fontSize, CGFloat multiplier) {
    if (fontSize <= 0.0 || multiplier <= 0.0) {
        return 0.0;
    }
    CGFloat snapped = (CGFloat)round((double)fontSize * (double)multiplier);
    return snapped >= 1.0 ? snapped : 1.0;
}

static NSUInteger gK93RegisteredFontCount = 0;
static BOOL gK93AttemptedRegistration = NO;
static BOOL gK93LiterataChecked = NO;
static BOOL gK93LiterataAvailable = NO;
static NSArray<NSString *> *gK93CachedAvailableFamilies = nil;
static CFMutableDictionaryRef gK93CTFontCache = NULL;
static NSMutableDictionary<NSString *, UIFont *> *gK93UIFontCache = nil;

static NSLock *K93FontCacheLock(void) {
    static NSLock *lock = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [[NSLock alloc] init];
        gK93CTFontCache = CFDictionaryCreateMutable(kCFAllocatorDefault,
                                                    kK93MaxCachedFonts,
                                                    &kCFTypeDictionaryKeyCallBacks,
                                                    &kCFTypeDictionaryValueCallBacks);
        gK93UIFontCache = [[NSMutableDictionary alloc] initWithCapacity:(NSUInteger)kK93MaxCachedFonts];
    });
    return lock;
}

static NSArray<NSURL *> *K93DiscoverBundledFontURLs(void) {
    NSBundle *bundle = [NSBundle mainBundle];
    NSArray<NSURL *> *urls = [bundle URLsForResourcesWithExtension:@"ttf" subdirectory:@"fonts"];
    if (urls.count > 0) {
        return urls;
    }

    /* Fallback for CLI --self-test invocation where bundlePath/fonts exists on disk */
    NSString *fontsDir = [bundle.bundlePath stringByAppendingPathComponent:@"fonts"];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if ([fm fileExistsAtPath:fontsDir isDirectory:&isDir] && isDir) {
        NSError *dirErr = nil;
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:fontsDir error:&dirErr];
        NSMutableArray<NSURL *> *found = [NSMutableArray array];
        for (NSString *name in [entries sortedArrayUsingSelector:@selector(compare:)]) {
            if ([[name.pathExtension lowercaseString] isEqualToString:@"ttf"]) {
                NSString *fullPath = [fontsDir stringByAppendingPathComponent:name];
                [found addObject:[NSURL fileURLWithPath:fullPath]];
            }
        }
        if (found.count > 0) {
            return found;
        }
    }

    /* Final fallback if TTFs were copied directly into the bundle root */
    urls = [bundle URLsForResourcesWithExtension:@"ttf" subdirectory:nil];
    return urls ?: @[];
}

static NSString *K93VerdanaPostScriptName(BOOL bold, BOOL italic) {
    if (bold && italic) return @"Verdana-BoldItalic";
    if (bold)           return @"Verdana-Bold";
    if (italic)         return @"Verdana-Italic";
    return @"Verdana";
}

static NSString *_Nullable K93ExplicitPostScriptName(NSString *family, BOOL bold, BOOL italic) {
    if ([family isEqualToString:K93FontFamilyLiterata]) {
        if (bold && italic) return @"Literata-BoldItalic";
        if (bold)           return @"Literata-Bold";
        if (italic)         return @"Literata-Italic";
        return @"Literata-Regular";
    }
    if ([family isEqualToString:K93FontFamilyAtkinson]) {
        if (bold && italic) return @"AtkinsonHyperlegibleNext-BoldItalic";
        if (bold)           return @"AtkinsonHyperlegibleNext-Bold";
        if (italic)         return @"AtkinsonHyperlegibleNext-Italic";
        return @"AtkinsonHyperlegibleNext-Regular";
    }
    if ([family isEqualToString:@"Iowan Old Style"]) {
        if (bold && italic) return @"IowanOldStyle-BoldItalic";
        if (bold)           return @"IowanOldStyle-Bold";
        if (italic)         return @"IowanOldStyle-Italic";
        return @"IowanOldStyle-Roman";
    }
    if ([family isEqualToString:@"Georgia"]) {
        if (bold && italic) return @"Georgia-BoldItalic";
        if (bold)           return @"Georgia-Bold";
        if (italic)         return @"Georgia-Italic";
        return @"Georgia";
    }
    if ([family isEqualToString:@"Palatino"]) {
        if (bold && italic) return @"Palatino-BoldItalic";
        if (bold)           return @"Palatino-Bold";
        if (italic)         return @"Palatino-Italic";
        return @"Palatino-Roman";
    }
    if ([family isEqualToString:@"Verdana"]) {
        return K93VerdanaPostScriptName(bold, italic);
    }
    if ([family isEqualToString:@"Charter"]) {
        if (bold && italic) return @"Charter-BoldItalic";
        if (bold)           return @"Charter-Bold";
        if (italic)         return @"Charter-Italic";
        return @"Charter-Roman";
    }
    if ([family isEqualToString:@"Athelas"]) {
        if (bold && italic) return @"Athelas-BoldItalic";
        if (bold)           return @"Athelas-Bold";
        if (italic)         return @"Athelas-Italic";
        return @"Athelas-Regular";
    }
    if ([family isEqualToString:@"Seravek"]) {
        if (bold && italic) return @"Seravek-BoldItalic";
        if (bold)           return @"Seravek-Bold";
        if (italic)         return @"Seravek-Italic";
        return @"Seravek";
    }
    if ([family isEqualToString:@"Avenir"]) {
        if (bold && italic) return @"Avenir-HeavyOblique";
        if (bold)           return @"Avenir-Heavy";
        if (italic)         return @"Avenir-BookOblique";
        return @"Avenir-Book";
    }
    if ([family isEqualToString:@"Helvetica Neue"]) {
        if (bold && italic) return @"HelveticaNeue-BoldItalic";
        if (bold)           return @"HelveticaNeue-Bold";
        if (italic)         return @"HelveticaNeue-Italic";
        return @"HelveticaNeue";
    }
    if ([family isEqualToString:@"Courier"]) {
        if (bold && italic) return @"Courier-BoldOblique";
        if (bold)           return @"Courier-Bold";
        if (italic)         return @"Courier-Oblique";
        return @"Courier";
    }
    return nil;
}

static CTFontRef K93AttachCascadeFallback(CTFontRef baseFont,
                                          NSString *fallbackPSName,
                                          CGFloat size) {
    if (baseFont == NULL || fallbackPSName.length == 0) {
        return baseFont;
    }
    CTFontDescriptorRef fallbackDesc =
        CTFontDescriptorCreateWithNameAndSize((__bridge CFStringRef)fallbackPSName, size);
    if (fallbackDesc == NULL) {
        return baseFont;
    }

    const void *cascadeItems[1] = { fallbackDesc };
    CFArrayRef cascadeList = CFArrayCreate(kCFAllocatorDefault,
                                           cascadeItems,
                                           1,
                                           &kCFTypeArrayCallBacks);
    CFRelease(fallbackDesc);
    if (cascadeList == NULL) {
        return baseFont;
    }

    const void *keys[1] = { kCTFontCascadeListAttribute };
    const void *vals[1] = { cascadeList };
    CFDictionaryRef attrs = CFDictionaryCreate(kCFAllocatorDefault,
                                               keys,
                                               vals,
                                               1,
                                               &kCFTypeDictionaryKeyCallBacks,
                                               &kCFTypeDictionaryValueCallBacks);
    CFRelease(cascadeList);
    if (attrs == NULL) {
        return baseFont;
    }

    CTFontDescriptorRef cascadeDesc = CTFontDescriptorCreateWithAttributes(attrs);
    CFRelease(attrs);
    if (cascadeDesc == NULL) {
        return baseFont;
    }

    CTFontRef updated = CTFontCreateCopyWithAttributes(baseFont, size, NULL, cascadeDesc);
    CFRelease(cascadeDesc);
    if (updated != NULL) {
        CFRelease(baseFont);
        return updated;
    }
    return baseFont;
}

@implementation K93FontManager

+ (NSArray<NSString *> *)bundledFontFilenames {
    return @[
        @"Literata-Regular.ttf",
        @"Literata-Italic.ttf",
        @"Literata-Bold.ttf",
        @"Literata-BoldItalic.ttf",
        @"AtkinsonHyperlegibleNext-Regular.ttf",
        @"AtkinsonHyperlegibleNext-Italic.ttf",
        @"AtkinsonHyperlegibleNext-Bold.ttf",
        @"AtkinsonHyperlegibleNext-BoldItalic.ttf"
    ];
}

+ (NSUInteger)registerBundledFonts {
    @synchronized (self) {
        if (gK93AttemptedRegistration && gK93RegisteredFontCount > 0) {
            return gK93RegisteredFontCount;
        }
        gK93AttemptedRegistration = YES;

        NSArray<NSURL *> *fontURLs = K93DiscoverBundledFontURLs();
        NSUInteger registered = 0;

        for (NSURL *url in fontURLs) {
            CFErrorRef cfError = NULL;
            bool ok = CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url,
                                                       kCTFontManagerScopeProcess,
                                                       &cfError);
            if (ok) {
                registered++;
            } else if (cfError != NULL) {
                CFIndex code = CFErrorGetCode(cfError);
                if (code == kCTFontManagerErrorAlreadyRegistered) {
                    registered++;
                }
                CFRelease(cfError);
            }
        }

        gK93RegisteredFontCount = registered;
        gK93LiterataChecked = NO;
        gK93CachedAvailableFamilies = nil;
        return gK93RegisteredFontCount;
    }
}

+ (BOOL)areBundledFontsRegistered {
    @synchronized (self) {
        return gK93RegisteredFontCount > 0;
    }
}

+ (void)ensureBundledFontsRegistered {
    if (!gK93AttemptedRegistration) {
        [self registerBundledFonts];
    }
}

+ (void)clearFontCache {
    NSLock *lock = K93FontCacheLock();
    [lock lock];
    if (gK93CTFontCache != NULL) {
        CFDictionaryRemoveAllValues(gK93CTFontCache);
    }
    [gK93UIFontCache removeAllObjects];
    gK93CachedAvailableFamilies = nil;
    [lock unlock];
}

+ (NSString *)normalizedFontFamily:(nullable NSString *)family {
    if (family.length == 0) {
        return [self defaultFontFamily];
    }
    if ([family isEqualToString:@"Atkinson Hyperlegible"] ||
        [family isEqualToString:@"AtkinsonHyperlegible"] ||
        [family isEqualToString:@"AtkinsonHyperlegibleNext"]) {
        return K93FontFamilyAtkinson;
    }
    if ([family isEqualToString:@"Literata 12pt"] ||
        [family isEqualToString:@"Literata 3"]) {
        return K93FontFamilyLiterata;
    }
    return family;
}

+ (NSString *)defaultFontFamily {
    [self ensureBundledFontsRegistered];
    NSLock *lock = K93FontCacheLock();
    [lock lock];
    if (!gK93LiterataChecked) {
        gK93LiterataAvailable = ([UIFont fontWithName:@"Literata-Regular" size:19.0] != nil);
        gK93LiterataChecked = YES;
    }
    BOOL available = gK93LiterataAvailable;
    [lock unlock];
    return available ? K93FontFamilyLiterata : K93FontFamilyFallbackSerif;
}

+ (NSArray<NSString *> *)availableFontFamilies {
    [self ensureBundledFontsRegistered];

    NSLock *lock = K93FontCacheLock();
    [lock lock];
    NSArray<NSString *> *cached = gK93CachedAvailableFamilies;
    [lock unlock];
    if (cached != nil) {
        return cached;
    }

    NSSet<NSString *> *installedFamilies = [NSSet setWithArray:[UIFont familyNames]];
    NSArray<NSString *> *preferredOrder = @[
        K93FontFamilyLiterata,
        K93FontFamilyAtkinson,
        @"Iowan Old Style",
        @"Georgia",
        @"Palatino",
        @"Verdana",
        @"Charter",
        @"Athelas",
        @"Seravek"
    ];

    NSMutableArray<NSString *> *result = [NSMutableArray arrayWithCapacity:preferredOrder.count];
    for (NSString *family in preferredOrder) {
        if ([installedFamilies containsObject:family]) {
            [result addObject:family];
        } else {
            /* Double-check explicit regular PostScript name for bundled fonts */
            NSString *psName = K93ExplicitPostScriptName(family, NO, NO);
            if (psName.length > 0 && [UIFont fontWithName:psName size:16.0] != nil) {
                [result addObject:family];
            }
        }
    }

    if (result.count == 0) {
        [result addObject:K93FontFamilyFallbackSerif];
    }

    NSArray<NSString *> *immutable = [result copy];
    [lock lock];
    gK93CachedAvailableFamilies = immutable;
    [lock unlock];
    return immutable;
}

+ (NSString *)displayNameForFontFamily:(NSString *)family {
    NSString *norm = [self normalizedFontFamily:family];
    if ([norm isEqualToString:K93FontFamilyAtkinson]) {
        return @"Atkinson";
    }
    if ([norm isEqualToString:@"Iowan Old Style"]) {
        return @"Iowan";
    }
    return norm;
}

+ (BOOL)fontFamilyUsesCyrillicFallback:(nullable NSString *)family {
    if (family.length == 0) {
        return NO;
    }
    NSString *norm = [self normalizedFontFamily:family];
    return [norm isEqualToString:K93FontFamilyAtkinson];
}

+ (CTFontRef)createCTFontForFamily:(nullable NSString *)family
                              size:(CGFloat)size
                              bold:(BOOL)bold
                            italic:(BOOL)italic {
    [self ensureBundledFontsRegistered];

    CGFloat safeSize = size > 1.0 ? size : 19.0;
    NSString *normFamily = [self normalizedFontFamily:family];
    NSString *cacheKey = [NSString stringWithFormat:@"%@|%.2f|%d|%d",
                          normFamily, (double)safeSize, bold ? 1 : 0, italic ? 1 : 0];

    NSLock *lock = K93FontCacheLock();
    [lock lock];
    if (gK93CTFontCache != NULL) {
        CTFontRef cached = (CTFontRef)CFDictionaryGetValue(gK93CTFontCache,
                                                           (__bridge CFStringRef)cacheKey);
        if (cached != NULL) {
            CFRetain(cached);
            [lock unlock];
            return cached;
        }
    }
    [lock unlock];

    BOOL needsCyrillicCascade = [self fontFamilyUsesCyrillicFallback:normFamily];
    CTFontRef font = NULL;

    /* 1. Try exact weight/italic PostScript name verified via UIFont */
    NSString *explicitPS = K93ExplicitPostScriptName(normFamily, bold, italic);
    if (explicitPS.length > 0 && [UIFont fontWithName:explicitPS size:safeSize] != nil) {
        font = CTFontCreateWithName((__bridge CFStringRef)explicitPS, safeSize, NULL);
    }

    /* 2. Try regular face + symbolic traits if styled PostScript lookup did not match */
    if (font == NULL) {
        NSString *basePS = K93ExplicitPostScriptName(normFamily, NO, NO);
        if (basePS.length == 0) {
            NSArray<NSString *> *familyFonts = [UIFont fontNamesForFamilyName:normFamily];
            if (familyFonts.count > 0) {
                basePS = familyFonts.firstObject;
            }
        }
        if (basePS.length > 0 && [UIFont fontWithName:basePS size:safeSize] != nil) {
            CTFontRef base = CTFontCreateWithName((__bridge CFStringRef)basePS, safeSize, NULL);
            if (base != NULL) {
                CTFontSymbolicTraits traits = 0;
                if (bold)   traits |= kCTFontTraitBold;
                if (italic) traits |= kCTFontTraitItalic;
                if (traits != 0) {
                    CTFontRef styled = CTFontCreateCopyWithSymbolicTraits(base, safeSize, NULL, traits, traits);
                    if (styled != NULL) {
                        CFRelease(base);
                        font = styled;
                    } else {
                        font = base;
                    }
                } else {
                    font = base;
                }
            }
        }
    }

    /* 3. Safe fallback to Georgia (always present on iOS 8) */
    if (font == NULL) {
        NSString *fallbackPS = K93ExplicitPostScriptName(K93FontFamilyFallbackSerif, bold, italic);
        if (fallbackPS.length == 0) {
            fallbackPS = K93FontFamilyFallbackSerif;
        }
        font = CTFontCreateWithName((__bridge CFStringRef)fallbackPS, safeSize, NULL);
    }

    /* 4. Attach Verdana Cyrillic cascade fallback for Atkinson Hyperlegible Next */
    if (font != NULL && needsCyrillicCascade) {
        NSString *verdanaPS = K93VerdanaPostScriptName(bold, italic);
        font = K93AttachCascadeFallback(font, verdanaPS, safeSize);
    }

    if (font != NULL) {
        [lock lock];
        if (gK93CTFontCache != NULL) {
            if (CFDictionaryGetCount(gK93CTFontCache) >= kK93MaxCachedFonts) {
                CFDictionaryRemoveAllValues(gK93CTFontCache);
            }
            CFDictionarySetValue(gK93CTFontCache, (__bridge CFStringRef)cacheKey, font);
        }
        [lock unlock];
    }

    return font;
}

+ (UIFont *)uiFontForFamily:(nullable NSString *)family
                       size:(CGFloat)size
                       bold:(BOOL)bold
                     italic:(BOOL)italic {
    [self ensureBundledFontsRegistered];

    CGFloat safeSize = size > 1.0 ? size : 19.0;
    NSString *normFamily = [self normalizedFontFamily:family];
    NSString *cacheKey = [NSString stringWithFormat:@"%@|%.2f|%d|%d",
                          normFamily, (double)safeSize, bold ? 1 : 0, italic ? 1 : 0];

    NSLock *lock = K93FontCacheLock();
    [lock lock];
    UIFont *cached = gK93UIFontCache[cacheKey];
    [lock unlock];
    if (cached != nil) {
        return cached;
    }

    BOOL needsCyrillicCascade = [self fontFamilyUsesCyrillicFallback:normFamily];
    UIFont *font = nil;
    NSString *explicitPS = K93ExplicitPostScriptName(normFamily, bold, italic);
    if (explicitPS.length > 0) {
        font = [UIFont fontWithName:explicitPS size:safeSize];
    }

    if (font == nil) {
        NSString *basePS = K93ExplicitPostScriptName(normFamily, NO, NO);
        if (basePS.length == 0) {
            NSArray<NSString *> *familyFonts = [UIFont fontNamesForFamilyName:normFamily];
            basePS = familyFonts.firstObject;
        }
        UIFont *base = basePS.length > 0 ? [UIFont fontWithName:basePS size:safeSize] : nil;
        if (base != nil && (bold || italic)) {
            UIFontDescriptorSymbolicTraits traits = 0;
            if (bold)   traits |= UIFontDescriptorTraitBold;
            if (italic) traits |= UIFontDescriptorTraitItalic;
            UIFontDescriptor *styledDesc = [base.fontDescriptor fontDescriptorWithSymbolicTraits:traits];
            if (styledDesc != nil) {
                font = [UIFont fontWithDescriptor:styledDesc size:safeSize];
            }
        }
        if (font == nil) {
            font = base;
        }
    }

    if (font == nil) {
        NSString *fallbackPS = K93ExplicitPostScriptName(K93FontFamilyFallbackSerif, bold, italic);
        font = [UIFont fontWithName:(fallbackPS ?: K93FontFamilyFallbackSerif) size:safeSize];
    }
    if (font == nil) {
        font = [UIFont systemFontOfSize:safeSize];
    }

    if (needsCyrillicCascade) {
        NSString *verdanaPS = K93VerdanaPostScriptName(bold, italic);
        UIFontDescriptor *fallbackDesc = [UIFontDescriptor fontDescriptorWithName:verdanaPS size:safeSize];
        UIFontDescriptor *cascaded = [font.fontDescriptor fontDescriptorByAddingAttributes:@{
            UIFontDescriptorCascadeListAttribute: @[ fallbackDesc ]
        }];
        UIFont *cascadedFont = [UIFont fontWithDescriptor:cascaded size:safeSize];
        if (cascadedFont != nil) {
            font = cascadedFont;
        }
    }

    if (font != nil) {
        [lock lock];
        if (gK93UIFontCache.count >= (NSUInteger)kK93MaxCachedFonts) {
            [gK93UIFontCache removeAllObjects];
        }
        gK93UIFontCache[cacheKey] = font;
        [lock unlock];
    }

    return font;
}

@end
