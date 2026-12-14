#import "K93FontManager.h"
#import "K93SFNTValidator.h"
#import "K93Database.h"
#import "K93BookModel.h"
#import "K93LibraryManager.h"
#import <math.h>

NSString * const K93FontFamilyLiterata             = @"Literata";
NSString * const K93FontFamilyAtkinson             = @"Atkinson Hyperlegible Next";
NSString * const K93FontFamilyFallbackSerif        = @"Georgia";
NSString * const K93FontFamilyCyrillicFallback     = @"Verdana";
NSString * const K93CustomFontsDidChangeNotification = @"K93CustomFontsDidChangeNotification";

static NSString * const kK93FontErrorDomain = @"org.olekkut.k93reader.font";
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

static NSString *gK93CustomFontsDirOverride = nil;
static NSString *gK93ActiveCustomFamily = nil;
static NSMutableDictionary<NSString *, NSMutableSet<NSURL *> *> *gK93RegisteredURLsByFamily = nil;
static NSMutableSet<NSURL *> *gK93AllRegisteredCustomURLs = nil;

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
        gK93RegisteredURLsByFamily = [[NSMutableDictionary alloc] init];
        gK93AllRegisteredCustomURLs = [[NSMutableSet alloc] init];
    });
    return lock;
}

static NSURL *K93StandardizedFileURL(NSString *path) {
    return [[NSURL fileURLWithPath:path] URLByStandardizingPath];
}

static NSString *K93SanitizeFontFilenameStem(NSString *raw) {
    NSMutableString *out = [NSMutableString stringWithCapacity:raw.length];
    for (NSUInteger i = 0; i < raw.length && out.length < 96; i++) {
        unichar c = [raw characterAtIndex:i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '_') {
            [out appendFormat:@"%C", c];
        } else if (c == ' ') {
            [out appendString:@"_"];
        }
    }
    return out.length > 0 ? out : @"CustomFont";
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

static NSString *_Nullable K93CustomPostScriptName(NSString *family, BOOL bold, BOOL italic) {
    NSArray<K93CustomFontRecord *> *records = [[K93Database sharedDatabase] customFontsForFamilyName:family];
    if (records.count == 0) {
        return nil;
    }

    NSString *bestPS = nil;
    NSInteger bestScore = -1;
    for (K93CustomFontRecord *rec in records) {
        if (rec.postscriptName.length == 0) continue;
        NSString *st = rec.styleName.lowercaseString ?: @"regular";
        BOOL recBold = ([st rangeOfString:@"bold"].location != NSNotFound ||
                        [st rangeOfString:@"heavy"].location != NSNotFound ||
                        [st rangeOfString:@"black"].location != NSNotFound);
        BOOL recItalic = ([st rangeOfString:@"italic"].location != NSNotFound ||
                          [st rangeOfString:@"oblique"].location != NSNotFound);

        NSInteger score = 10;
        if (recBold == bold && recItalic == italic) {
            score = 100;
        } else if (!recBold && !recItalic) {
            score = 50;
        } else if (recBold == bold || recItalic == italic) {
            score = 30;
        }

        if (score > bestScore) {
            bestScore = score;
            bestPS = rec.postscriptName;
        }
    }
    return bestPS;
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
        NSLock *lock = K93FontCacheLock();
        [lock lock];
        gK93CachedAvailableFamilies = nil;
        [lock unlock];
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

+ (void)invalidateCustomFontCache {
    NSLock *lock = K93FontCacheLock();
    [lock lock];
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

+ (NSArray<NSString *> *)bundledFontFamilies {
    [self ensureBundledFontsRegistered];
    NSSet<NSString *> *installedFamilies = [NSSet setWithArray:[UIFont familyNames]];
    NSArray<NSString *> *bundledOrder = @[ K93FontFamilyLiterata, K93FontFamilyAtkinson ];
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:bundledOrder.count];
    for (NSString *family in bundledOrder) {
        if ([installedFamilies containsObject:family]) {
            [out addObject:family];
        } else {
            NSString *psName = K93ExplicitPostScriptName(family, NO, NO);
            if (psName.length > 0 && [UIFont fontWithName:psName size:16.0] != nil) {
                [out addObject:family];
            }
        }
    }
    return [out copy];
}

+ (NSArray<NSString *> *)customFontFamilies {
    NSArray<K93CustomFontRecord *> *records = [[K93Database sharedDatabase] allCustomFonts];
    if (records.count == 0) {
        return @[];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSMutableArray<NSString *> *families = [NSMutableArray array];
    for (K93CustomFontRecord *rec in records) {
        if (rec.familyName.length == 0 || rec.filePath.length == 0) continue;
        if (![fm fileExistsAtPath:rec.filePath]) continue;
        if ([rec.familyName isEqualToString:K93FontFamilyLiterata] ||
            [rec.familyName isEqualToString:K93FontFamilyAtkinson]) {
            continue;
        }
        if (![seen containsObject:rec.familyName]) {
            [seen addObject:rec.familyName];
            [families addObject:rec.familyName];
        }
    }
    [families sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    return [families copy];
}

+ (NSArray<NSString *> *)systemFontFamilies {
    NSSet<NSString *> *installedFamilies = [NSSet setWithArray:[UIFont familyNames]];
    NSArray<NSString *> *systemOrder = @[
        @"Iowan Old Style",
        @"Georgia",
        @"Palatino",
        @"Verdana",
        @"Charter",
        @"Athelas",
        @"Seravek"
    ];
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:systemOrder.count];
    for (NSString *family in systemOrder) {
        if ([installedFamilies containsObject:family]) {
            [out addObject:family];
        }
    }
    return [out copy];
}

+ (BOOL)isCustomFontFamily:(nullable NSString *)family {
    if (family.length == 0) {
        return NO;
    }
    NSString *norm = [self normalizedFontFamily:family];
    if ([norm isEqualToString:K93FontFamilyLiterata] ||
        [norm isEqualToString:K93FontFamilyAtkinson]) {
        return NO;
    }
    NSArray<K93CustomFontRecord *> *recs = [[K93Database sharedDatabase] customFontsForFamilyName:norm];
    if (recs.count == 0) {
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (K93CustomFontRecord *rec in recs) {
        if (rec.filePath.length > 0 && [fm fileExistsAtPath:rec.filePath]) {
            return YES;
        }
    }
    return NO;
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

    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    for (NSString *f in [self bundledFontFamilies]) {
        if (![seen containsObject:f]) {
            [seen addObject:f];
            [result addObject:f];
        }
    }
    for (NSString *f in [self customFontFamilies]) {
        if (![seen containsObject:f]) {
            [seen addObject:f];
            [result addObject:f];
        }
    }
    for (NSString *f in [self systemFontFamilies]) {
        if (![seen containsObject:f]) {
            [seen addObject:f];
            [result addObject:f];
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

#pragma mark - Lazy Custom Font Pipeline

+ (NSString *)customFontsDirectory {
    NSLock *lock = K93FontCacheLock();
    [lock lock];
    NSString *overrideDir = [gK93CustomFontsDirOverride copy];
    [lock unlock];
    if (overrideDir.length > 0) {
        return overrideDir;
    }
    return [K93DefaultLibraryDirectory stringByAppendingPathComponent:@".fonts"];
}

+ (void)setCustomFontsDirectory:(nullable NSString *)directoryPath {
    NSLock *lock = K93FontCacheLock();
    [lock lock];
    gK93CustomFontsDirOverride = (directoryPath.length > 0) ? [directoryPath copy] : nil;
    gK93CachedAvailableFamilies = nil;
    [lock unlock];
}

+ (nullable NSString *)activeCustomFontFamily {
    NSLock *lock = K93FontCacheLock();
    [lock lock];
    NSString *fam = [gK93ActiveCustomFamily copy];
    [lock unlock];
    return fam;
}

+ (NSArray<NSURL *> *)registeredCustomFontURLs {
    NSLock *lock = K93FontCacheLock();
    [lock lock];
    NSArray<NSURL *> *urls = [gK93AllRegisteredCustomURLs allObjects];
    [lock unlock];
    return urls ?: @[];
}

+ (BOOL)registerCustomFontAtURL:(NSURL *)url
                          error:(NSError * _Nullable * _Nullable)error {
    if (!url || !url.isFileURL) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FontErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid font file URL"}];
        }
        return NO;
    }

    NSURL *stdURL = [url URLByStandardizingPath];
    CFErrorRef cfErr = NULL;
    bool ok = CTFontManagerRegisterFontsForURL((__bridge CFURLRef)stdURL,
                                               kCTFontManagerScopeProcess,
                                               &cfErr);
    if (!ok && cfErr != NULL) {
        CFIndex code = CFErrorGetCode(cfErr);
        if (code == kCTFontManagerErrorAlreadyRegistered) {
            ok = true;
        } else if (error) {
            *error = (__bridge NSError *)cfErr;
        }
        CFRelease(cfErr);
    }

    if (ok) {
        NSLock *lock = K93FontCacheLock();
        [lock lock];
        [gK93AllRegisteredCustomURLs addObject:stdURL];
        [lock unlock];
    }
    return ok ? YES : NO;
}

+ (BOOL)unregisterCustomFontAtURL:(NSURL *)url
                            error:(NSError * _Nullable * _Nullable)error {
    if (!url || !url.isFileURL) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FontErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid font file URL"}];
        }
        return NO;
    }

    NSURL *stdURL = [url URLByStandardizingPath];
    CFErrorRef cfErr = NULL;
    bool ok = CTFontManagerUnregisterFontsForURL((__bridge CFURLRef)stdURL,
                                                 kCTFontManagerScopeProcess,
                                                 &cfErr);
    if (!ok && cfErr != NULL) {
        CFIndex code = CFErrorGetCode(cfErr);
        if (code == kCTFontManagerErrorNotRegistered) {
            ok = true;
        } else if (error) {
            *error = (__bridge NSError *)cfErr;
        }
        CFRelease(cfErr);
    }

    NSLock *lock = K93FontCacheLock();
    [lock lock];
    [gK93AllRegisteredCustomURLs removeObject:stdURL];
    for (NSMutableSet<NSURL *> *set in gK93RegisteredURLsByFamily.allValues) {
        [set removeObject:stdURL];
    }
    [lock unlock];

    return ok ? YES : NO;
}

+ (void)registerActiveCustomFontIfNeeded:(nullable NSString *)activeFamily {
    if (activeFamily.length == 0) {
        return;
    }
    NSString *norm = [self normalizedFontFamily:activeFamily];
    if ([self isCustomFontFamily:norm]) {
        [self activateCustomFontFamily:norm error:nil];
    }
}

+ (BOOL)activateCustomFontFamily:(nullable NSString *)family
                           error:(NSError * _Nullable * _Nullable)error {
    NSString *norm = (family.length > 0) ? [self normalizedFontFamily:family] : nil;
    NSArray<K93CustomFontRecord *> *targetRecords = nil;
    if (norm.length > 0 &&
        ![norm isEqualToString:K93FontFamilyLiterata] &&
        ![norm isEqualToString:K93FontFamilyAtkinson]) {
        targetRecords = [[K93Database sharedDatabase] customFontsForFamilyName:norm];
    }

    BOOL isCustomTarget = (targetRecords.count > 0);

    /* Collect previously registered custom URLs for any other family. */
    NSMutableSet<NSURL *> *targetURLs = [NSMutableSet set];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (isCustomTarget) {
        for (K93CustomFontRecord *rec in targetRecords) {
            if (rec.filePath.length > 0 && [fm fileExistsAtPath:rec.filePath]) {
                [targetURLs addObject:K93StandardizedFileURL(rec.filePath)];
            }
        }
    }

    NSLock *lock = K93FontCacheLock();
    [lock lock];
    NSMutableArray<NSURL *> *toUnregister = [NSMutableArray array];
    for (NSURL *u in gK93AllRegisteredCustomURLs) {
        if (![targetURLs containsObject:u]) {
            [toUnregister addObject:u];
        }
    }
    NSString *prevActive = [gK93ActiveCustomFamily copy];
    [lock unlock];

    for (NSURL *u in toUnregister) {
        [self unregisterCustomFontAtURL:u error:nil];
    }

    if (!isCustomTarget || targetURLs.count == 0) {
        [lock lock];
        gK93ActiveCustomFamily = nil;
        [gK93RegisteredURLsByFamily removeAllObjects];
        if (toUnregister.count > 0 || prevActive != nil) {
            if (gK93CTFontCache != NULL) CFDictionaryRemoveAllValues(gK93CTFontCache);
            [gK93UIFontCache removeAllObjects];
        }
        [lock unlock];
        if (isCustomTarget && targetURLs.count == 0) {
            if (error) {
                *error = [NSError errorWithDomain:kK93FontErrorDomain
                                             code:-2
                                         userInfo:@{NSLocalizedDescriptionKey: @"Custom font files missing on disk"}];
            }
            return NO;
        }
        return YES;
    }

    NSUInteger registeredCount = 0;
    NSError *lastErr = nil;
    NSMutableSet<NSURL *> *newlyActiveURLs = [NSMutableSet set];
    for (NSURL *u in targetURLs) {
        NSError *regErr = nil;
        if ([self registerCustomFontAtURL:u error:&regErr]) {
            registeredCount++;
            [newlyActiveURLs addObject:u];
        } else if (regErr) {
            lastErr = regErr;
        }
    }

    [lock lock];
    gK93ActiveCustomFamily = (registeredCount > 0) ? [norm copy] : nil;
    [gK93RegisteredURLsByFamily removeAllObjects];
    if (registeredCount > 0) {
        gK93RegisteredURLsByFamily[norm] = newlyActiveURLs;
    }
    if (toUnregister.count > 0 || ![prevActive isEqualToString:gK93ActiveCustomFamily]) {
        if (gK93CTFontCache != NULL) CFDictionaryRemoveAllValues(gK93CTFontCache);
        [gK93UIFontCache removeAllObjects];
    }
    [lock unlock];

    if (registeredCount == 0) {
        if (error) {
            *error = lastErr ?: [NSError errorWithDomain:kK93FontErrorDomain
                                                    code:-3
                                                userInfo:@{NSLocalizedDescriptionKey: @"Failed to register custom font URL"}];
        }
        return NO;
    }
    return YES;
}

+ (NSUInteger)unregisterNonActiveCustomFonts {
    NSLock *lock = K93FontCacheLock();
    [lock lock];
    NSSet<NSURL *> *keep = (gK93ActiveCustomFamily.length > 0)
        ? [gK93RegisteredURLsByFamily[gK93ActiveCustomFamily] copy]
        : nil;
    NSMutableArray<NSURL *> *toUnregister = [NSMutableArray array];
    for (NSURL *u in gK93AllRegisteredCustomURLs) {
        if (!keep || ![keep containsObject:u]) {
            [toUnregister addObject:u];
        }
    }
    [lock unlock];

    NSUInteger count = 0;
    for (NSURL *u in toUnregister) {
        if ([self unregisterCustomFontAtURL:u error:nil]) {
            count++;
        }
    }
    return count;
}

+ (NSUInteger)unregisterAllCustomFonts {
    NSLock *lock = K93FontCacheLock();
    [lock lock];
    NSArray<NSURL *> *allURLs = [gK93AllRegisteredCustomURLs allObjects];
    gK93ActiveCustomFamily = nil;
    [gK93RegisteredURLsByFamily removeAllObjects];
    [lock unlock];

    NSUInteger count = 0;
    for (NSURL *u in allURLs) {
        if ([self unregisterCustomFontAtURL:u error:nil]) {
            count++;
        }
    }
    [self clearFontCache];
    return count;
}

+ (nullable K93CustomFontRecord *)installCustomFontFromPath:(NSString *)stagedFilePath
                                           originalFilename:(nullable NSString *)originalFilename
                                                      error:(NSError * _Nullable * _Nullable)error {
    if (stagedFilePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FontErrorDomain
                                         code:K93_SFNT_ERR_INVALID_ARG
                                     userInfo:@{NSLocalizedDescriptionKey: @"Missing staged font file path"}];
        }
        return nil;
    }

    k93_sfnt_info_t info;
    char errBuf[256];
    memset(&info, 0, sizeof(info));
    memset(errBuf, 0, sizeof(errBuf));

    k93_sfnt_status_t st = k93_sfnt_validate_file(stagedFilePath.UTF8String, &info, errBuf, sizeof(errBuf));
    if (st != K93_SFNT_OK) {
        NSString *msg = (errBuf[0] != '\0')
            ? [NSString stringWithUTF8String:errBuf]
            : [NSString stringWithUTF8String:k93_sfnt_status_string(st)];
        if (error) {
            *error = [NSError errorWithDomain:kK93FontErrorDomain
                                         code:(NSInteger)st
                                     userInfo:@{NSLocalizedDescriptionKey: msg ?: @"Invalid SFNT font file"}];
        }
        return nil;
    }

    NSString *familyName = [NSString stringWithUTF8String:info.family_name] ?: @"CustomFont";
    NSString *styleName = [NSString stringWithUTF8String:info.style_name] ?: @"Regular";
    NSString *psName = [NSString stringWithUTF8String:info.postscript_name] ?: @"CustomFont";

    NSString *fontsDir = [self customFontsDirectory];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:fontsDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        if (error) *error = dirErr;
        return nil;
    }

    NSString *ext = info.is_opentype_cff ? @"otf" : @"ttf";
    NSString *origExt = originalFilename.pathExtension.lowercaseString;
    if ([origExt isEqualToString:@"otf"] || [origExt isEqualToString:@"ttf"]) {
        ext = origExt;
    }

    NSString *safeStem = K93SanitizeFontFilenameStem(psName);
    NSString *destName = [NSString stringWithFormat:@"%@.%@", safeStem, ext];
    NSString *destPath = [fontsDir stringByAppendingPathComponent:destName];

    /* Unregister prior copy at destination path if replacing an existing file. */
    NSURL *destURL = K93StandardizedFileURL(destPath);
    if ([fm fileExistsAtPath:destPath]) {
        [self unregisterCustomFontAtURL:destURL error:nil];
        [fm removeItemAtPath:destPath error:nil];
    }

    NSError *copyErr = nil;
    if (![fm copyItemAtPath:stagedFilePath toPath:destPath error:&copyErr]) {
        if (error) *error = copyErr;
        return nil;
    }

    K93CustomFontRecord *rec = [[K93CustomFontRecord alloc] init];
    rec.familyName = familyName;
    rec.styleName = styleName;
    rec.postscriptName = psName;
    rec.filePath = destPath;
    rec.fileSize = (int64_t)info.file_size;
    rec.addedAt = [[NSDate date] timeIntervalSince1970];

    K93CustomFontRecord *saved = [[K93Database sharedDatabase] upsertCustomFont:rec];
    if (!saved) {
        [fm removeItemAtPath:destPath error:nil];
        if (error) {
            *error = [NSError errorWithDomain:kK93FontErrorDomain
                                         code:-10
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to persist custom font record in SQLite"}];
        }
        return nil;
    }

    [self invalidateCustomFontCache];

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93CustomFontsDidChangeNotification
                                                            object:nil];
    });
    return saved;
}

+ (BOOL)deleteCustomFontRecord:(K93CustomFontRecord *)record error:(NSError * _Nullable * _Nullable)error {
    if (!record) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FontErrorDomain
                                         code:-404
                                     userInfo:@{NSLocalizedDescriptionKey: @"Custom font not found"}];
        }
        return NO;
    }

    if (record.filePath.length > 0) {
        NSURL *url = K93StandardizedFileURL(record.filePath);
        [self unregisterCustomFontAtURL:url error:nil];
        [[NSFileManager defaultManager] removeItemAtPath:record.filePath error:nil];
    }

    BOOL deleted = [[K93Database sharedDatabase] deleteCustomFontWithId:record.fontId];
    if (!deleted && record.filePath.length > 0) {
        deleted = [[K93Database sharedDatabase] deleteCustomFontAtPath:record.filePath];
    }

    NSLock *lock = K93FontCacheLock();
    [lock lock];
    if (gK93ActiveCustomFamily && [gK93ActiveCustomFamily isEqualToString:record.familyName]) {
        NSArray<K93CustomFontRecord *> *remaining = [[K93Database sharedDatabase] customFontsForFamilyName:record.familyName];
        if (remaining.count == 0) {
            gK93ActiveCustomFamily = nil;
        }
    }
    [lock unlock];

    [self clearFontCache];

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93CustomFontsDidChangeNotification
                                                            object:nil];
    });
    return deleted;
}

+ (BOOL)deleteCustomFontWithId:(int64_t)fontId
                         error:(NSError * _Nullable * _Nullable)error {
    K93CustomFontRecord *rec = [[K93Database sharedDatabase] customFontForId:fontId];
    return [self deleteCustomFontRecord:rec error:error];
}

+ (BOOL)deleteCustomFontWithPostScriptName:(NSString *)postscriptName
                                     error:(NSError * _Nullable * _Nullable)error {
    if (postscriptName.length == 0) {
        return [self deleteCustomFontRecord:nil error:error];
    }
    K93CustomFontRecord *rec = [[K93Database sharedDatabase] customFontForPostscriptName:postscriptName];
    return [self deleteCustomFontRecord:rec error:error];
}

+ (NSArray<K93CustomFontRecord *> *)installedCustomFontRecords {
    return [[K93Database sharedDatabase] allCustomFonts] ?: @[];
}

#pragma mark - Font Creation & Caching

+ (CTFontRef)createCTFontForFamily:(nullable NSString *)family
                              size:(CGFloat)size
                              bold:(BOOL)bold
                            italic:(BOOL)italic {
    [self ensureBundledFontsRegistered];

    CGFloat safeSize = size > 1.0 ? size : 19.0;
    NSString *normFamily = [self normalizedFontFamily:family];

    /* Lazily register active custom family or unregister prior custom family on switch. */
    BOOL isCustom = [self isCustomFontFamily:normFamily];
    NSString *activeCustom = [self activeCustomFontFamily];
    if (isCustom) {
        if (![activeCustom isEqualToString:normFamily]) {
            [self activateCustomFontFamily:normFamily error:nil];
        }
    } else if (activeCustom != nil) {
        [self activateCustomFontFamily:nil error:nil];
    }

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
    if (explicitPS.length == 0 && isCustom) {
        explicitPS = K93CustomPostScriptName(normFamily, bold, italic);
    }
    if (explicitPS.length > 0 && [UIFont fontWithName:explicitPS size:safeSize] != nil) {
        font = CTFontCreateWithName((__bridge CFStringRef)explicitPS, safeSize, NULL);
    }

    /* 2. Try regular face + symbolic traits if styled PostScript lookup did not match */
    if (font == NULL) {
        NSString *basePS = K93ExplicitPostScriptName(normFamily, NO, NO);
        if (basePS.length == 0 && isCustom) {
            basePS = K93CustomPostScriptName(normFamily, NO, NO);
        }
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
    NSString *activeCustom = [gK93ActiveCustomFamily copy];
    [lock unlock];
    if (cached != nil) {
        return cached;
    }

    BOOL needsCyrillicCascade = [self fontFamilyUsesCyrillicFallback:normFamily];
    UIFont *font = nil;
    NSString *explicitPS = K93ExplicitPostScriptName(normFamily, bold, italic);

    /* Never eagerly register inactive custom fonts during UI picker preview queries. */
    BOOL isActiveCustom = (activeCustom != nil && [activeCustom isEqualToString:normFamily]);
    if (explicitPS.length == 0 && isActiveCustom) {
        explicitPS = K93CustomPostScriptName(normFamily, bold, italic);
    }
    if (explicitPS.length > 0) {
        font = [UIFont fontWithName:explicitPS size:safeSize];
    }

    if (font == nil) {
        NSString *basePS = K93ExplicitPostScriptName(normFamily, NO, NO);
        if (basePS.length == 0 && isActiveCustom) {
            basePS = K93CustomPostScriptName(normFamily, NO, NO);
        }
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
