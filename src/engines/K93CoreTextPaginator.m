#import "K93CoreTextPaginator.h"
#import "K93Database.h"
#import "K93FontManager.h"
#import "K93EPUBParser.h"
#import "K93FB2Parser.h"
#import "K93MOBIParser.h"
#import "K93RTFParser.h"
#import "K93HTMLParser.h"
#import "K93DOCXParser.h"
#import "K93MarkupParser.h"
#import "../core/K93MemoryCoordinator.h"
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

static NSString *const kK93BlockTypeAttr    = @"K93BlockType";
static NSString *const kK93ImageInfoAttr    = @"K93ImageInfo";

#pragma mark - Layout Config

@implementation K93TextLayoutConfig

+ (NSArray<NSString *> *)availableFontFamilies {
    return [K93FontManager availableFontFamilies];
}

+ (instancetype)configFromSettings:(K93BookSettings *)settings viewportSize:(CGSize)viewportSize {
    K93TextLayoutConfig *cfg = [[K93TextLayoutConfig alloc] init];
    K93BookSettings *s = settings ?: [K93BookSettings defaultSettingsForBookId:0];

    cfg.fontFamily       = [K93FontManager normalizedFontFamily:s.fontFamily];
    cfg.fontSize         = fmin(34.0, fmax(12.0, s.fontSize > 0 ? s.fontSize : 19.0));
    cfg.lineHeight       = fmin(1.8, fmax(1.1, s.lineHeight > 0 ? s.lineHeight : 1.45));
    CGFloat rawMarginH   = (s.marginHorizontal > 0.5) ? s.marginHorizontal : 72.0;
    CGFloat rawMarginV   = (s.marginVertical > 0.5) ? s.marginVertical : 36.0;
    cfg.marginHorizontal = fmin(120.0, fmax(16.0, rawMarginH));
    cfg.marginVertical   = fmin(100.0, fmax(16.0, rawMarginV));
    cfg.alignment        = s.textAlignment;
    cfg.columnMode       = (s.columnMode >= K93ColumnModeAuto && s.columnMode <= K93ColumnModeTwo)
        ? s.columnMode
        : K93ColumnModeAuto;
    cfg.themeMode        = s.themeMode;
    cfg.hyphenationEnabled      = s.hyphenationEnabled;
    cfg.overridePublisherStyles = s.overridePublisherStyles;
    cfg.paragraphSpacing        = fmin(1.2, fmax(0.0, s.paragraphSpacing));
    cfg.firstLineIndent         = fmin(48.0, fmax(0.0, s.firstLineIndent));
    cfg.viewportSize     = viewportSize;

    switch (s.themeMode) {
        case K93ThemeModeSepia:
            /* Warm Sepia: Canvas #F0E6D2, Ink #2D241C, Muted #6E5E4E, Accent #7A4B2A */
            cfg.backgroundColor     = [UIColor colorWithRed:0xF0 / 255.0 green:0xE6 / 255.0 blue:0xD2 / 255.0 alpha:1.0];
            cfg.textColor           = [UIColor colorWithRed:0x2D / 255.0 green:0x24 / 255.0 blue:0x1C / 255.0 alpha:1.0];
            cfg.accentColor         = [UIColor colorWithRed:0x7A / 255.0 green:0x4B / 255.0 blue:0x2A / 255.0 alpha:1.0];
            cfg.codeBackgroundColor = [UIColor colorWithRed:0xE7 / 255.0 green:0xDC / 255.0 blue:0xC5 / 255.0 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithRed:0x6E / 255.0 green:0x5E / 255.0 blue:0x4E / 255.0 alpha:1.0];
            break;
        case K93ThemeModeEInk:
            /* E-Ink Matte: Canvas #E6E4DE, Ink #1A1A1A, Muted #555450, Accent #222222 */
            cfg.backgroundColor     = [UIColor colorWithRed:0xE6 / 255.0 green:0xE4 / 255.0 blue:0xDE / 255.0 alpha:1.0];
            cfg.textColor           = [UIColor colorWithRed:0x1A / 255.0 green:0x1A / 255.0 blue:0x1A / 255.0 alpha:1.0];
            cfg.accentColor         = [UIColor colorWithRed:0x22 / 255.0 green:0x22 / 255.0 blue:0x22 / 255.0 alpha:1.0];
            cfg.codeBackgroundColor = [UIColor colorWithRed:0xDC / 255.0 green:0xDA / 255.0 blue:0xD3 / 255.0 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithRed:0x55 / 255.0 green:0x54 / 255.0 blue:0x50 / 255.0 alpha:1.0];
            break;
        case K93ThemeModeNight:
            /* Night IPS (Slate): Canvas #16181C, Ink #C8CCD2, Muted #888E99, Accent #7BA8C7 */
            cfg.backgroundColor     = [UIColor colorWithRed:0x16 / 255.0 green:0x18 / 255.0 blue:0x1C / 255.0 alpha:1.0];
            cfg.textColor           = [UIColor colorWithRed:0xC8 / 255.0 green:0xCC / 255.0 blue:0xD2 / 255.0 alpha:1.0];
            cfg.accentColor         = [UIColor colorWithRed:0x7B / 255.0 green:0xA8 / 255.0 blue:0xC7 / 255.0 alpha:1.0];
            cfg.codeBackgroundColor = [UIColor colorWithRed:0x1E / 255.0 green:0x21 / 255.0 blue:0x27 / 255.0 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithRed:0x88 / 255.0 green:0x8E / 255.0 blue:0x99 / 255.0 alpha:1.0];
            break;
        case K93ThemeModeWarmNight:
            /* Warm Night: Canvas #181715, Ink #CBC4B8, Muted #8E877D, Accent #C49A6C */
            cfg.backgroundColor     = [UIColor colorWithRed:0x18 / 255.0 green:0x17 / 255.0 blue:0x15 / 255.0 alpha:1.0];
            cfg.textColor           = [UIColor colorWithRed:0xCB / 255.0 green:0xC4 / 255.0 blue:0xB8 / 255.0 alpha:1.0];
            cfg.accentColor         = [UIColor colorWithRed:0xC4 / 255.0 green:0x9A / 255.0 blue:0x6C / 255.0 alpha:1.0];
            cfg.codeBackgroundColor = [UIColor colorWithRed:0x21 / 255.0 green:0x1F / 255.0 blue:0x1C / 255.0 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithRed:0x8E / 255.0 green:0x87 / 255.0 blue:0x7D / 255.0 alpha:1.0];
            break;
        case K93ThemeModeDay:
        default:
            /* Day Paper: Canvas #F7F5F0, Ink #1E1D1B, Muted #5E5B55, Accent #2E5A78 */
            cfg.backgroundColor     = [UIColor colorWithRed:0xF7 / 255.0 green:0xF5 / 255.0 blue:0xF0 / 255.0 alpha:1.0];
            cfg.textColor           = [UIColor colorWithRed:0x1E / 255.0 green:0x1D / 255.0 blue:0x1B / 255.0 alpha:1.0];
            cfg.accentColor         = [UIColor colorWithRed:0x2E / 255.0 green:0x5A / 255.0 blue:0x78 / 255.0 alpha:1.0];
            cfg.codeBackgroundColor = [UIColor colorWithRed:0xEE / 255.0 green:0xEB / 255.0 blue:0xE4 / 255.0 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithRed:0x5E / 255.0 green:0x5B / 255.0 blue:0x55 / 255.0 alpha:1.0];
            break;
    }

    return cfg;
}

- (BOOL)isLightTheme {
    return (self.themeMode != K93ThemeModeNight && self.themeMode != K93ThemeModeWarmNight);
}

- (BOOL)isLandscapeViewport {
    CGSize vp = self.viewportSize;
    if (vp.width < 120.0) vp.width = 768.0;
    if (vp.height < 120.0) vp.height = 1024.0;
    return (vp.width > vp.height);
}

- (NSInteger)resolvedColumnCount {
    CGSize vp = self.viewportSize;
    if (vp.width < 120.0) vp.width = 768.0;
    if (vp.height < 120.0) vp.height = 1024.0;
    if (self.columnMode == K93ColumnModeOne) {
        return 1;
    }
    if (vp.width <= vp.height || vp.width < 600.0) {
        return 1;
    }
    if (self.columnMode == K93ColumnModeTwo) {
        return 2;
    }
    /* Auto: 1 column in Portrait, 2 columns in Landscape when fontSize <= 20pt */
    return (self.fontSize <= 20.001) ? 2 : 1;
}

- (CGFloat)snappedLineHeight {
    return K93SnappedLineHeight(self.fontSize, self.lineHeight);
}

- (NSString *)fontCacheKey {
    NSString *fam = [K93FontManager normalizedFontFamily:self.fontFamily];
    return [NSString stringWithFormat:@"%@|%.1f|%.2f|%.0f|%.0f|%.0f|%ld|hy%d|ov%d|ps%.2f|in%.0f",
            fam,
            (double)self.fontSize,
            (double)self.lineHeight,
            (double)[self snappedLineHeight],
            (double)self.marginHorizontal,
            (double)self.marginVertical,
            (long)self.alignment,
            self.hyphenationEnabled ? 1 : 0,
            self.overridePublisherStyles ? 1 : 0,
            (double)self.paragraphSpacing,
            (double)self.firstLineIndent];
}

- (NSString *)viewportCacheKey {
    CGSize vp = self.viewportSize;
    if (vp.width < 120.0) vp.width = 768.0;
    if (vp.height < 120.0) vp.height = 1024.0;
    NSString *orient = (vp.width > vp.height) ? @"landscape" : @"portrait";
    NSInteger cols = [self resolvedColumnCount];
    return [NSString stringWithFormat:@"%ldx%ld|%@|%ldcol",
            (long)llround(vp.width), (long)llround(vp.height), orient, (long)cols];
}

- (id)copyWithZone:(NSZone *)zone {
    K93TextLayoutConfig *c = [[[self class] allocWithZone:zone] init];
    c.fontFamily = self.fontFamily;
    c.fontSize = self.fontSize;
    c.lineHeight = self.lineHeight;
    c.marginHorizontal = self.marginHorizontal;
    c.marginVertical = self.marginVertical;
    c.alignment = self.alignment;
    c.columnMode = self.columnMode;
    c.themeMode = self.themeMode;
    c.hyphenationEnabled = self.hyphenationEnabled;
    c.overridePublisherStyles = self.overridePublisherStyles;
    c.paragraphSpacing = self.paragraphSpacing;
    c.firstLineIndent = self.firstLineIndent;
    c.viewportSize = self.viewportSize;
    c.textColor = self.textColor;
    c.backgroundColor = self.backgroundColor;
    c.accentColor = self.accentColor;
    c.codeBackgroundColor = self.codeBackgroundColor;
    c.mutedTextColor = self.mutedTextColor;
    return c;
}

@end

@implementation K93PageSlice
@end

#pragma mark - Inline Image Run Delegate Attachment

@interface K93ImageAttachmentInfo : NSObject
@property (nonatomic, copy) NSString *href;
@property (nonatomic, copy) NSString *altText;
@property (nonatomic, assign) CGFloat width;
@property (nonatomic, assign) CGFloat height;
@end

@implementation K93ImageAttachmentInfo
@end

static CGFloat K93ImgDelegateGetAscent(void *refCon) {
    K93ImageAttachmentInfo *info = (__bridge K93ImageAttachmentInfo *)refCon;
    return info ? info.height : 120.0;
}

static CGFloat K93ImgDelegateGetDescent(void *refCon) {
    (void)refCon;
    return 4.0;
}

static CGFloat K93ImgDelegateGetWidth(void *refCon) {
    K93ImageAttachmentInfo *info = (__bridge K93ImageAttachmentInfo *)refCon;
    return info ? info.width : 160.0;
}

#pragma mark - Font & Color Helpers

static CTFontRef K93CreateFont(NSString *family, CGFloat size, BOOL bold, BOOL italic) {
    return [K93FontManager createCTFontForFamily:family size:size bold:bold italic:italic];
}

static CTParagraphStyleRef K93CreateParagraphStyle(CTTextAlignment align,
                                                   CGFloat snappedLineHeight,
                                                   CGFloat lineHeightMultiple,
                                                   CGFloat paragraphSpacing,
                                                   CGFloat paragraphSpacingBefore,
                                                   CGFloat firstLineHeadIndent,
                                                   CGFloat headIndent,
                                                   CGFloat tailIndent) {
    CGFloat pSpacing = round(paragraphSpacing);
    CGFloat pBefore  = round(paragraphSpacingBefore);
    if (snappedLineHeight > 0.0) {
        CGFloat minLH = snappedLineHeight;
        CGFloat maxLH = snappedLineHeight;
        CTParagraphStyleSetting settings[] = {
            { kCTParagraphStyleSpecifierAlignment, sizeof(align), &align },
            { kCTParagraphStyleSpecifierMinimumLineHeight, sizeof(minLH), &minLH },
            { kCTParagraphStyleSpecifierMaximumLineHeight, sizeof(maxLH), &maxLH },
            { kCTParagraphStyleSpecifierParagraphSpacing, sizeof(pSpacing), &pSpacing },
            { kCTParagraphStyleSpecifierParagraphSpacingBefore, sizeof(pBefore), &pBefore },
            { kCTParagraphStyleSpecifierFirstLineHeadIndent, sizeof(firstLineHeadIndent), &firstLineHeadIndent },
            { kCTParagraphStyleSpecifierHeadIndent, sizeof(headIndent), &headIndent },
            { kCTParagraphStyleSpecifierTailIndent, sizeof(tailIndent), &tailIndent }
        };
        return CTParagraphStyleCreate(settings, sizeof(settings) / sizeof(settings[0]));
    }
    CTParagraphStyleSetting settings[] = {
        { kCTParagraphStyleSpecifierAlignment, sizeof(align), &align },
        { kCTParagraphStyleSpecifierLineHeightMultiple, sizeof(lineHeightMultiple), &lineHeightMultiple },
        { kCTParagraphStyleSpecifierParagraphSpacing, sizeof(pSpacing), &pSpacing },
        { kCTParagraphStyleSpecifierParagraphSpacingBefore, sizeof(pBefore), &pBefore },
        { kCTParagraphStyleSpecifierFirstLineHeadIndent, sizeof(firstLineHeadIndent), &firstLineHeadIndent },
        { kCTParagraphStyleSpecifierHeadIndent, sizeof(headIndent), &headIndent },
        { kCTParagraphStyleSpecifierTailIndent, sizeof(tailIndent), &tailIndent }
    };
    return CTParagraphStyleCreate(settings, sizeof(settings) / sizeof(settings[0]));
}

static UIColor *K93ColorFromHex(NSString *hex, CGFloat alpha) {
    if (hex.length < 6) {
        return [UIColor colorWithRed:1.0 green:0.90 blue:0.45 alpha:alpha];
    }
    NSString *clean = [hex hasPrefix:@"#"] ? [hex substringFromIndex:1] : hex;
    unsigned int rgb = 0;
    NSScanner *sc = [NSScanner scannerWithString:clean];
    if (![sc scanHexInt:&rgb]) {
        return [UIColor colorWithRed:1.0 green:0.90 blue:0.45 alpha:alpha];
    }
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:alpha];
}

#pragma mark - Native CoreText Soft Hyphenation Helpers

static BOOL K93IsPolishDistinctDiacritic(unichar c) {
    switch (c) {
        case 0x0104: case 0x0105: /* A/a ogonek */
        case 0x0106: case 0x0107: /* C/c acute */
        case 0x0118: case 0x0119: /* E/e ogonek */
        case 0x0141: case 0x0142: /* L/l stroke */
        case 0x0143: case 0x0144: /* N/n acute */
        case 0x015A: case 0x015B: /* S/s acute */
        case 0x0179: case 0x017A: /* Z/z acute */
        case 0x017B: case 0x017C: /* Z/z dot above */
            return YES;
        default:
            return NO;
    }
}

static NSString *K93DetectHyphenationLocale(NSString *sampleText, NSString *languageHint) {
    if (sampleText.length > 0) {
        NSUInteger scanLen = MIN(sampleText.length, (NSUInteger)4096U);
        NSUInteger cyrillicCount = 0;
        NSUInteger polishDistinct = 0;
        NSUInteger letterCount = 0;
        CFCharacterSetRef letters = CFCharacterSetGetPredefined(kCFCharacterSetLetter);

        for (NSUInteger i = 0; i < scanLen; i++) {
            unichar c = [sampleText characterAtIndex:i];
            if (c >= 0x0400 && c <= 0x04FF) {
                cyrillicCount++;
                letterCount++;
            } else if (K93IsPolishDistinctDiacritic(c)) {
                polishDistinct++;
                letterCount++;
            } else if (CFCharacterSetIsCharacterMember(letters, c)) {
                letterCount++;
            }
        }

        if (cyrillicCount >= 3 || (cyrillicCount > 0 && letterCount > 0 && cyrillicCount * 4 >= letterCount)) {
            return @"ru_RU";
        }
        if (polishDistinct >= 1) {
            return @"pl_PL";
        }
    }

    if (languageHint.length > 0) {
        NSString *hint = [[languageHint stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        if ([hint hasPrefix:@"pl"]) return @"pl_PL";
        if ([hint hasPrefix:@"ru"]) return @"ru_RU";
        if ([hint hasPrefix:@"en"]) return @"en_US";
    }

    return @"en_US";
}

static CFLocaleRef K93CreateSystemHyphenationLocaleRef(NSString *localeIdentifier) {
    NSString *locId = (localeIdentifier.length > 0) ? localeIdentifier : @"en_US";
    CFLocaleRef loc = CFLocaleCreate(kCFAllocatorDefault, (__bridge CFStringRef)locId);
    if (loc != NULL && CFStringIsHyphenationAvailableForLocale(loc)) {
        return loc;
    }
    if (loc != NULL) {
        CFRelease(loc);
        loc = NULL;
    }

    /* Try 2-letter base language code (e.g. pl_PL -> pl, ru_RU -> ru) if regional table unavailable */
    NSRange sep = [locId rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"_-"]];
    if (sep.location != NSNotFound && sep.location >= 2) {
        NSString *base = [locId substringToIndex:sep.location];
        CFLocaleRef baseLoc = CFLocaleCreate(kCFAllocatorDefault, (__bridge CFStringRef)base);
        if (baseLoc != NULL && CFStringIsHyphenationAvailableForLocale(baseLoc)) {
            return baseLoc;
        }
        if (baseLoc != NULL) {
            CFRelease(baseLoc);
        }
    }
    return NULL;
}

typedef struct {
    CFLocaleRef cfLocale;    /* NULL if OS has no ICU hyphenation table for this locale */
    BOOL polishFallback;     /* YES when pl_PL/pl uses zero-RAM Polish orthographic syllable fallback */
    BOOL ownedLocale;        /* YES if caller must CFRelease(cfLocale) */
} K93HyphenatorContext;

static K93HyphenatorContext K93AcquireHyphenatorContext(NSString *localeIdentifier) {
    static CFLocaleRef sEnLocale = NULL;
    static CFLocaleRef sPlLocale = NULL;
    static CFLocaleRef sRuLocale = NULL;
    static dispatch_once_t sOnceToken;
    dispatch_once(&sOnceToken, ^{
        sEnLocale = K93CreateSystemHyphenationLocaleRef(@"en_US");
        sPlLocale = K93CreateSystemHyphenationLocaleRef(@"pl_PL");
        sRuLocale = K93CreateSystemHyphenationLocaleRef(@"ru_RU");
    });

    NSString *locId = (localeIdentifier.length > 0) ? localeIdentifier : @"en_US";
    K93HyphenatorContext ctx = { NULL, NO, NO };
    if ([locId isEqualToString:@"en_US"] || [locId isEqualToString:@"en"]) {
        ctx.cfLocale = sEnLocale;
        return ctx;
    }
    if ([locId isEqualToString:@"ru_RU"] || [locId isEqualToString:@"ru"]) {
        ctx.cfLocale = sRuLocale;
        return ctx;
    }
    if ([locId isEqualToString:@"pl_PL"] || [locId isEqualToString:@"pl"]) {
        ctx.cfLocale = sPlLocale;
        ctx.polishFallback = (sPlLocale == NULL);
        return ctx;
    }

    ctx.cfLocale = K93CreateSystemHyphenationLocaleRef(locId);
    ctx.ownedLocale = (ctx.cfLocale != NULL);
    if (ctx.cfLocale == NULL && [[locId lowercaseString] hasPrefix:@"pl"]) {
        ctx.polishFallback = YES;
    }
    return ctx;
}

static void K93ReleaseHyphenatorContext(K93HyphenatorContext *ctx) {
    if (ctx && ctx->ownedLocale && ctx->cfLocale != NULL) {
        CFRelease(ctx->cfLocale);
        ctx->cfLocale = NULL;
        ctx->ownedLocale = NO;
    }
}

static unichar K93PolishLower(unichar c) {
    if (c >= 'A' && c <= 'Z') return (unichar)(c + ('a' - 'A'));
    switch (c) {
        case 0x0104: return 0x0105; /* A -> a ogonek */
        case 0x0106: return 0x0107; /* C -> c acute */
        case 0x0118: return 0x0119; /* E -> e ogonek */
        case 0x0141: return 0x0142; /* L -> l stroke */
        case 0x0143: return 0x0144; /* N -> n acute */
        case 0x00D3: return 0x00F3; /* O -> o acute */
        case 0x015A: return 0x015B; /* S -> s acute */
        case 0x0179: return 0x017A; /* Z -> z acute */
        case 0x017B: return 0x017C; /* Z -> z dot above */
        default: return c;
    }
}

static BOOL K93IsPolishVowel(unichar c) {
    unichar lc = K93PolishLower(c);
    switch (lc) {
        case 'a': case 'e': case 'i': case 'o': case 'u': case 'y':
        case 0x0105: /* a ogonek */
        case 0x0119: /* e ogonek */
        case 0x00F3: /* o acute */
            return YES;
        default:
            return NO;
    }
}

static BOOL K93IsPolishDigraph(unichar c1, unichar c2) {
    unichar a = K93PolishLower(c1);
    unichar b = K93PolishLower(c2);
    if (a == 'c' && (b == 'h' || b == 'z')) return YES;
    if (a == 'r' && b == 'z') return YES;
    if (a == 's' && b == 'z') return YES;
    if (a == 'd' && (b == 'z' || b == 0x017A || b == 0x017C)) return YES;
    return NO;
}

/*
 * Zero-RAM Polish orthographic syllable fallback for iOS 8.4.1 (where ICU omits pl_PL).
 * Splits V-CV / VC-CV across Polish vowels (a, a-ogonek, e, e-ogonek, i, o, o-acute, u, y),
 * treats palatalizing i+vowel as one nucleus, preserves digraphs (ch, cz, dz, d-z-dot, d-z-acute, rz, sz),
 * and enforces >= 2 characters at both word start and end.
 * Outputs break offsets in ASCENDING order into outBreaks (capacity maxBreaks).
 */
static NSUInteger K93HyphenatePolishWord(const UniChar *chars,
                                         NSUInteger wStart,
                                         NSUInteger wEnd,
                                         NSUInteger *outBreaks,
                                         NSUInteger maxBreaks) {
    NSUInteger wLen = wEnd - wStart;
    if (wLen < 6 || maxBreaks == 0) return 0;

    NSUInteger vStarts[64];
    NSUInteger vEnds[64];
    NSUInteger vCount = 0;

    NSUInteger p = wStart;
    while (p < wEnd && vCount < 64) {
        if (K93IsPolishVowel(chars[p])) {
            NSUInteger vs = p;
            NSUInteger ve = p + 1;
            /* Palatalizing 'i' before another vowel (ia, ie, io, iu, ia-ogonek, ie-ogonek, io-acute) stays one nucleus */
            if (K93PolishLower(chars[vs]) == 'i' && ve < wEnd && K93IsPolishVowel(chars[ve])) {
                ve++;
            }
            vStarts[vCount] = vs;
            vEnds[vCount] = ve;
            vCount++;
            p = ve;
        } else {
            p++;
        }
    }

    if (vCount < 2) return 0;

    NSUInteger count = 0;
    NSUInteger lastBp = wStart;
    for (NSUInteger v = 0; v + 1 < vCount && count < maxBreaks; v++) {
        NSUInteger cStart = vEnds[v];
        NSUInteger cEnd = vStarts[v + 1];
        if (cEnd <= cStart) continue;
        NSUInteger cLen = cEnd - cStart;

        NSUInteger bp = cStart;
        if (cLen == 1) {
            bp = cStart; /* V-CV */
        } else if (cLen == 2) {
            if (K93IsPolishDigraph(chars[cStart], chars[cStart + 1])) {
                bp = cStart; /* Keep digraph intact with following vowel */
            } else {
                bp = cStart + 1; /* VC-CV */
            }
        } else {
            /* 3+ consonants: split after first consonant (or after leading digraph) */
            if (K93IsPolishDigraph(chars[cStart], chars[cStart + 1])) {
                bp = cStart + 2;
            } else {
                bp = cStart + 1;
            }
            if (bp < cEnd && bp > cStart && K93IsPolishDigraph(chars[bp - 1], chars[bp])) {
                bp = (bp > cStart + 1) ? (bp - 1) : (bp + 1);
            }
            if (bp >= cEnd) {
                bp = cStart;
            }
        }

        if (bp >= wStart + 2 && bp <= wEnd - 2 && bp > lastBp) {
            outBreaks[count++] = bp;
            lastBp = bp;
        }
    }
    return count;
}

static NSUInteger K93CountBreaksBeforeOffset(NSUInteger origOffset,
                                             const NSUInteger *breaks,
                                             NSUInteger breakCount,
                                             BOOL inclusive) {
    NSUInteger lo = 0;
    NSUInteger hi = breakCount;
    while (lo < hi) {
        NSUInteger mid = lo + ((hi - lo) >> 1);
        if (inclusive ? (breaks[mid] <= origOffset) : (breaks[mid] < origOffset)) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

static NSString *K93SoftHyphenateStringWithContext(NSString *text,
                                                   K93HyphenatorContext ctx,
                                                   NSUInteger minWordLen,
                                                   NSInteger *outInsertedCount,
                                                   NSUInteger **outOrigBreaks,
                                                   NSUInteger *outBreakCount) {
    if (outInsertedCount) *outInsertedCount = 0;
    if (outOrigBreaks) *outOrigBreaks = NULL;
    if (outBreakCount) *outBreakCount = 0;

    NSUInteger len = text.length;
    if (minWordLen < 6) minWordLen = 6;
    if (len < minWordLen || (ctx.cfLocale == NULL && !ctx.polishFallback)) {
        return text ?: @"";
    }

    UniChar stackBuf[512];
    UniChar *heapChars = NULL;
    const UniChar *srcChars = CFStringGetCharactersPtr((__bridge CFStringRef)text);
    if (srcChars == NULL) {
        if (len <= 512) {
            [text getCharacters:stackBuf range:NSMakeRange(0, len)];
            srcChars = stackBuf;
        } else {
            heapChars = (UniChar *)malloc(len * sizeof(UniChar));
            if (heapChars == NULL) {
                return text;
            }
            [text getCharacters:heapChars range:NSMakeRange(0, len)];
            srcChars = heapChars;
        }
    }

    CFCharacterSetRef letterSet = CFCharacterSetGetPredefined(kCFCharacterSetLetter);
    CFStringRef cfText = (__bridge CFStringRef)text;

    NSUInteger breaksCap = 0;
    NSUInteger breaksCount = 0;
    NSUInteger *breaks = NULL;

    NSUInteger i = 0;
    while (i < len) {
        if (!CFCharacterSetIsCharacterMember(letterSet, srcChars[i])) {
            i++;
            continue;
        }
        NSUInteger wStart = i;
        while (i < len && CFCharacterSetIsCharacterMember(letterSet, srcChars[i])) {
            i++;
        }
        NSUInteger wEnd = i;
        NSUInteger wLen = wEnd - wStart;
        if (wLen < minWordLen) {
            continue;
        }

        NSUInteger wordBreaks[64];
        NSUInteger wbCount = 0;
        BOOL wordBreaksDescending = NO;

        if (ctx.cfLocale != NULL) {
            CFRange wordRange = CFRangeMake((CFIndex)wStart, (CFIndex)wLen);
            CFIndex cursor = (CFIndex)(wEnd - 1);
            wordBreaksDescending = YES;

            while (cursor > (CFIndex)(wStart + 2) && wbCount < 64) {
                UTF32Char hyChar = 0;
                CFIndex hy = CFStringGetHyphenationLocationBeforeIndex(cfText, cursor, wordRange, 0, ctx.cfLocale, &hyChar);
                if (hy == kCFNotFound || hy <= (CFIndex)(wStart + 1) || hy >= cursor) {
                    break;
                }
                if (hy <= (CFIndex)(wEnd - 2)) {
                    wordBreaks[wbCount++] = (NSUInteger)hy;
                }
                cursor = hy;
            }
        } else if (ctx.polishFallback) {
            wbCount = K93HyphenatePolishWord(srcChars, wStart, wEnd, wordBreaks, 64);
            wordBreaksDescending = NO;
        }

        if (wbCount > 0) {
            if (breaks == NULL) {
                breaksCap = (wbCount > 64) ? (wbCount * 2) : 64;
                breaks = (NSUInteger *)malloc(breaksCap * sizeof(NSUInteger));
                if (breaks == NULL) {
                    break;
                }
            } else if (breaksCount + wbCount > breaksCap) {
                NSUInteger newCap = breaksCap * 2;
                while (newCap < breaksCount + wbCount) newCap *= 2;
                NSUInteger *grown = (NSUInteger *)realloc(breaks, newCap * sizeof(NSUInteger));
                if (grown == NULL) {
                    break;
                }
                breaks = grown;
                breaksCap = newCap;
            }
            if (wordBreaksDescending) {
                for (NSInteger k = (NSInteger)wbCount - 1; k >= 0; k--) {
                    breaks[breaksCount++] = wordBreaks[k];
                }
            } else {
                for (NSUInteger k = 0; k < wbCount; k++) {
                    breaks[breaksCount++] = wordBreaks[k];
                }
            }
        }
    }

    if (breaksCount == 0 || breaks == NULL) {
        if (breaks != NULL) free(breaks);
        if (heapChars != NULL) free(heapChars);
        return text;
    }

    NSUInteger outLen = len + breaksCount;
    UniChar *dstChars = (UniChar *)malloc(outLen * sizeof(UniChar));
    if (dstChars == NULL) {
        free(breaks);
        if (heapChars != NULL) free(heapChars);
        return text;
    }

    NSUInteger srcPos = 0;
    NSUInteger dstPos = 0;
    for (NSUInteger b = 0; b < breaksCount; b++) {
        NSUInteger bp = breaks[b];
        if (bp > srcPos && bp <= len) {
            NSUInteger seg = bp - srcPos;
            memcpy(dstChars + dstPos, srcChars + srcPos, seg * sizeof(UniChar));
            dstPos += seg;
            srcPos = bp;
        }
        dstChars[dstPos++] = 0x00AD; /* U+00AD SOFT HYPHEN */
    }
    if (srcPos < len) {
        NSUInteger rem = len - srcPos;
        memcpy(dstChars + dstPos, srcChars + srcPos, rem * sizeof(UniChar));
        dstPos += rem;
    }

    if (heapChars != NULL) free(heapChars);
    NSString *result = [[NSString alloc] initWithCharactersNoCopy:dstChars
                                                           length:dstPos
                                                     freeWhenDone:YES];
    if (result == nil) {
        free(dstChars);
    }
    if (outInsertedCount) *outInsertedCount = result ? (NSInteger)breaksCount : 0;
    if (outOrigBreaks && outBreakCount && result != nil) {
        *outOrigBreaks = breaks;
        *outBreakCount = breaksCount;
    } else {
        free(breaks);
        if (outOrigBreaks) *outOrigBreaks = NULL;
        if (outBreakCount) *outBreakCount = 0;
    }
    return result ?: text;
}

#pragma mark - Paginator Implementation

@interface K93CoreTextPaginator () {
    NSUInteger _generation;
    dispatch_queue_t _bgQueue;
    CTFrameRef _fastFirstPageLeftFrame;
    CTFrameRef _fastFirstPageRightFrame;
}
@property (nonatomic, readwrite, strong) K93TextDocument *document;
@property (nonatomic, readwrite, strong) K93TextLayoutConfig *layoutConfig;
@property (nonatomic, readwrite) NSInteger totalPageCount;
@property (nonatomic, readwrite) NSInteger totalCharacterCount;
@property (nonatomic, readwrite) BOOL isPaginationComplete;
@property (nonatomic, readwrite) NSInteger paginatedChapterCount;
@property (nonatomic, readwrite) BOOL usedChapterCache;

@property (nonatomic, strong) K93Book *attachedBook;
@property (nonatomic, strong) K93Database *attachedDatabase;

/* Per-chapter pagination tables (protected by @synchronized(self)) */
@property (nonatomic, strong) NSMutableArray<NSNumber *> *chapterPageCounts;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *chapterPageOffsets;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *chapterCharCounts;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *chapterCharStarts;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *chapterPaginated;
@property (nonatomic, strong) NSMutableArray<id>         *chapterSlices; /* NSArray<K93PageSlice *> * or NSNull */

/* Bounded caches for low Peak RSS (< 25 MB on iPad 2) */
@property (nonatomic, strong) NSCache *chapterAttrCache;
@property (nonatomic, strong) NSCache *inlineImageCache;

/* Warm-open Page-0 fast single-frame cache (pixel-identical to full chapter Page 0, zero double-shaping!) */
@property (nonatomic, assign) NSInteger fastFirstPageChapter;
@property (nonatomic, strong) K93PageSlice *fastFirstPageSlice;
@property (nonatomic, strong) NSAttributedString *fastFirstPageAttr;
@property (nonatomic, assign) CGSize fastFirstPageViewportSize;
@property (nonatomic, assign) CGRect fastFirstPageLeftCTRect;
@property (nonatomic, assign) CGRect fastFirstPageRightCTRect;
@property (nonatomic, copy) NSString *cachedHyphenationLocale;
@end

@implementation K93CoreTextPaginator

+ (NSString *)detectedHyphenationLocaleForText:(NSString *)sampleText
                                  languageHint:(NSString *)languageHint {
    return K93DetectHyphenationLocale(sampleText, languageHint);
}

+ (NSString *)softHyphenatedString:(NSString *)text
                  localeIdentifier:(NSString *)localeIdentifier
                  outInsertedCount:(NSInteger *)outInsertedCount {
    if (outInsertedCount) *outInsertedCount = 0;
    if (text.length < 6) {
        return text ?: @"";
    }
    NSString *resolvedLoc = (localeIdentifier.length > 0)
        ? localeIdentifier
        : K93DetectHyphenationLocale(text, nil);
    K93HyphenatorContext ctx = K93AcquireHyphenatorContext(resolvedLoc);
    if (ctx.cfLocale == NULL && !ctx.polishFallback) {
        return text;
    }
    NSString *out = K93SoftHyphenateStringWithContext(text, ctx, 6, outInsertedCount, NULL, NULL);
    K93ReleaseHyphenatorContext(&ctx);
    return out;
}

- (NSString *)resolvedHyphenationLocaleForChapter:(K93TextChapter *)chapter {
    @synchronized(self) {
        if (self.cachedHyphenationLocale.length > 0) {
            return self.cachedHyphenationLocale;
        }
    }
    NSMutableString *sample = [NSMutableString stringWithCapacity:1024];
    for (K93TextBlock *blk in chapter.blocks) {
        if (blk.text.length > 0) {
            [sample appendString:blk.text];
            [sample appendString:@" "];
            if (sample.length >= 1024) break;
        }
    }
    NSString *detected = K93DetectHyphenationLocale(sample, self.document.language);
    if (sample.length >= 64) {
        @synchronized(self) {
            self.cachedHyphenationLocale = detected;
        }
    }
    return detected;
}

+ (NSCache *)sharedInlineImageCache {
    static NSCache *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 4;
        cache.totalCostLimit = 2 * 1024 * 1024; /* Strict 2 MB shared cap across warm re-opens */
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification *note) {
                                                          (void)note;
                                                          [cache removeAllObjects];
                                                      }];
        [[NSNotificationCenter defaultCenter] addObserverForName:K93MemoryCoordinatorEvictPageCacheNotification
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification *note) {
                                                          (void)note;
                                                          [cache removeAllObjects];
                                                      }];
    });
    return cache;
}

+ (NSCache *)sharedImageDimensionCache {
    static NSCache *dimCache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dimCache = [[NSCache alloc] init];
        dimCache.countLimit = 64;
    });
    return dimCache;
}

- (CGFloat)effectiveDisplayScale {
    CGFloat s = [UIScreen mainScreen].scale;
    return (s >= 1.0) ? s : 1.0;
}

- (NSString *)sharedKeyForHref:(NSString *)href maxPx:(NSInteger)maxPx {
    NSString *fp = self.document.filePath ?: @"";
    if (maxPx > 0) {
        return [NSString stringWithFormat:@"%@|%@|%ld", fp, href ?: @"", (long)maxPx];
    }
    return [NSString stringWithFormat:@"%@|%@", fp, href ?: @""];
}

- (instancetype)initWithDocument:(K93TextDocument *)document {
    self = [super init];
    if (!self) return nil;

    _document = document;
    _generation = 0;
    _bgQueue = dispatch_queue_create("org.olekkut.k93reader.paginator.bg", DISPATCH_QUEUE_SERIAL);
    dispatch_set_target_queue(_bgQueue, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));

    _chapterPageCounts = [NSMutableArray array];
    _chapterPageOffsets = [NSMutableArray array];
    _chapterCharCounts = [NSMutableArray array];
    _chapterCharStarts = [NSMutableArray array];
    _chapterPaginated = [NSMutableArray array];
    _chapterSlices = [NSMutableArray array];

    _chapterAttrCache = [[NSCache alloc] init];
    _chapterAttrCache.countLimit = 6;
    _chapterAttrCache.totalCostLimit = 4 * 1024 * 1024; /* Strict 4 MB attributed string cap */

    _inlineImageCache = [[NSCache alloc] init];
    _inlineImageCache.countLimit = 6;
    _inlineImageCache.totalCostLimit = 8 * 1024 * 1024; /* Strict 8 MB inline image cap */
    _fastFirstPageChapter = -1;

    return self;
}

- (void)clearFastFirstPageLocked {
    self.fastFirstPageChapter = -1;
    self.fastFirstPageSlice = nil;
    self.fastFirstPageAttr = nil;
    self.fastFirstPageViewportSize = CGSizeZero;
    self.fastFirstPageLeftCTRect = CGRectZero;
    self.fastFirstPageRightCTRect = CGRectZero;
    if (_fastFirstPageLeftFrame != NULL) {
        CFRelease(_fastFirstPageLeftFrame);
        _fastFirstPageLeftFrame = NULL;
    }
    if (_fastFirstPageRightFrame != NULL) {
        CFRelease(_fastFirstPageRightFrame);
        _fastFirstPageRightFrame = NULL;
    }
}

- (void)dealloc {
    [self cancelBackgroundPagination];
    [self clearFastFirstPageLocked];
}

- (void)attachBook:(K93Book *)book database:(K93Database *)database {
    @synchronized(self) {
        self.attachedBook = [book copy];
        self.attachedDatabase = database;
    }
}

- (void)cancelBackgroundPagination {
    @synchronized(self) {
        _generation++;
    }
}

- (void)clearCaches {
    [self.inlineImageCache removeAllObjects];
    [self.chapterAttrCache removeAllObjects];
    @synchronized(self) {
        [self clearFastFirstPageLocked];
    }
}

- (NSInteger)activeColumnCount {
    @synchronized(self) {
        return self.layoutConfig ? [self.layoutConfig resolvedColumnCount] : 1;
    }
}

- (void)columnRectsForBounds:(CGRect)bounds
                      config:(K93TextLayoutConfig *)cfg
                 outLeftRect:(CGRect *)outLeft
                outRightRect:(CGRect *)outRight
              outColumnCount:(NSInteger *)outCount {
    NSInteger cols = cfg ? [cfg resolvedColumnCount] : 1;
    CGFloat marginV = cfg ? cfg.marginVertical : 36.0;
    CGFloat h = fmax(120.0, floor(bounds.size.height - marginV * 2.0));
    CGFloat y = floor((bounds.size.height - h) * 0.5);

    if (cols == 2 && bounds.size.width > bounds.size.height && bounds.size.width >= 600.0) {
        /* Landscape 2-column geometry: on 1024pt iPad 2 -> left (x=56, w=432), gutter=48, right (x=536, w=432) */
        CGFloat gutter = 48.0;
        CGFloat outerMargin = 56.0;
        if (bounds.size.width < 800.0) {
            outerMargin = fmax(24.0, floor(bounds.size.width * 0.055));
            gutter = fmax(24.0, floor(bounds.size.width * 0.045));
        }
        CGFloat colW = floor((bounds.size.width - outerMargin * 2.0 - gutter) * 0.5);
        if (colW < 180.0) colW = 180.0;
        CGFloat totalW = colW * 2.0 + gutter;
        CGFloat leftX = floor((bounds.size.width - totalW) * 0.5);
        CGFloat rightX = leftX + colW + gutter;

        if (outLeft)  *outLeft  = CGRectMake(leftX, y, colW, h);
        if (outRight) *outRight = CGRectMake(rightX, y, colW, h);
        if (outCount) *outCount = 2;
        return;
    }

    CGFloat marginH = cfg ? cfg.marginHorizontal : 72.0;
    CGFloat w = fmax(120.0, floor(bounds.size.width - marginH * 2.0));
    CGFloat x = floor((bounds.size.width - w) * 0.5);
    if (outLeft)  *outLeft  = CGRectMake(x, y, w, h);
    if (outRight) *outRight = CGRectZero;
    if (outCount) *outCount = 1;
}

- (void)columnRectsForBounds:(CGRect)bounds
                 outLeftRect:(CGRect *)outLeft
                outRightRect:(CGRect *)outRight
              outColumnCount:(NSInteger *)outCount {
    K93TextLayoutConfig *cfg = nil;
    @synchronized(self) {
        cfg = self.layoutConfig;
    }
    [self columnRectsForBounds:bounds config:cfg outLeftRect:outLeft outRightRect:outRight outColumnCount:outCount];
}

- (void)textColumnHorizontalSpanForBounds:(CGRect)bounds
                                 outInset:(CGFloat *)outInset
                                 outWidth:(CGFloat *)outWidth {
    CGRect leftRect = CGRectZero;
    CGRect rightRect = CGRectZero;
    NSInteger cols = 1;
    [self columnRectsForBounds:bounds outLeftRect:&leftRect outRightRect:&rightRect outColumnCount:&cols];
    CGFloat inset = leftRect.origin.x;
    CGFloat width = (cols == 2 && !CGRectIsEmpty(rightRect))
        ? (CGRectGetMaxX(rightRect) - leftRect.origin.x)
        : leftRect.size.width;
    if (outInset) *outInset = inset;
    if (outWidth) *outWidth = width;
}

- (CGRect)contentRectForBounds:(CGRect)bounds config:(K93TextLayoutConfig *)cfg {
    CGRect leftRect = CGRectZero;
    [self columnRectsForBounds:bounds config:cfg outLeftRect:&leftRect outRightRect:NULL outColumnCount:NULL];
    return leftRect;
}

- (CGSize)normalizedViewportForConfig:(K93TextLayoutConfig *)cfg {
    CGSize vp = cfg.viewportSize;
    if (vp.width < 120.0) vp.width = 768.0;
    if (vp.height < 120.0) vp.height = 1024.0;
    return vp;
}

- (CGSize)measureImageSizeForHref:(NSString *)href maxWidth:(CGFloat)maxW maxHeight:(CGFloat)maxH {
    CGSize natural = CGSizeZero;
    NSString *dimKey = [self sharedKeyForHref:href maxPx:0];
    NSValue *cachedDim = [[K93CoreTextPaginator sharedImageDimensionCache] objectForKey:dimKey];
    if (cachedDim != nil) {
        natural = cachedDim.CGSizeValue;
    }

    CGImageSourceRef src = NULL;
    if (natural.width <= 1.0 || natural.height <= 1.0) {
        natural = CGSizeMake(fmin(maxW, 320.0), fmin(maxH, 200.0));
        NSData *data = [self.document resourceDataForHref:href];
        if (data.length > 0) {
            src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
            if (src != NULL) {
                NSDictionary *props = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
                CGFloat pw = [props[(id)kCGImagePropertyPixelWidth] doubleValue];
                CGFloat ph = [props[(id)kCGImagePropertyPixelHeight] doubleValue];
                if (pw > 1.0 && ph > 1.0) {
                    natural = CGSizeMake(pw, ph);
                    [[K93CoreTextPaginator sharedImageDimensionCache] setObject:[NSValue valueWithCGSize:natural]
                                                                         forKey:dimKey];
                }
            }
        }
    }

    CGFloat scale = 1.0;
    if (natural.width > maxW) scale = fmin(scale, maxW / natural.width);
    if (natural.height > maxH) scale = fmin(scale, maxH / natural.height);
    CGFloat dw = fmax(48.0, floor(natural.width * scale));
    CGFloat dh = fmax(32.0, floor(natural.height * scale));

    /* If we already opened CGImageSourceRef, decode & cache the 1x/native-scale thumbnail now
     * so drawPageAtIndex: avoids a second ZIP extraction + decode! */
    if (src != NULL) {
        CGFloat dispScale = [self effectiveDisplayScale];
        NSInteger maxPx = (NSInteger)ceil(fmax(dw, dh) * dispScale);
        if (maxPx < 64) maxPx = 320;
        if (maxPx > 1200) maxPx = 1200;

        NSString *imgKey = [self sharedKeyForHref:href maxPx:maxPx];
        if ([[K93CoreTextPaginator sharedInlineImageCache] objectForKey:imgKey] == nil) {
            NSDictionary *opts = @{
                (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                (id)kCGImageSourceShouldCacheImmediately: @YES,
                (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                (id)kCGImageSourceThumbnailMaxPixelSize: @(maxPx)
            };
            CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
            if (cgImg != NULL) {
                UIImage *img = [UIImage imageWithCGImage:cgImg];
                CGImageRelease(cgImg);
                NSUInteger cost = (NSUInteger)(img.size.width * img.size.height * 4.0);
                [self.inlineImageCache setObject:img forKey:href cost:cost];
                [[K93CoreTextPaginator sharedInlineImageCache] setObject:img forKey:imgKey cost:cost];
            }
        }
        CFRelease(src);
    }

    return CGSizeMake(dw, dh);
}

- (NSAttributedString *)buildAttributedStringForChapter:(K93TextChapter *)chapter
                                                 config:(K93TextLayoutConfig *)cfg
                                            contentSize:(CGSize)contentSize {
    return [self buildAttributedStringForChapter:chapter config:cfg contentSize:contentSize maxChars:0 maxHeightBudget:0.0];
}

- (NSAttributedString *)buildAttributedStringForChapter:(K93TextChapter *)chapter
                                                 config:(K93TextLayoutConfig *)cfg
                                            contentSize:(CGSize)contentSize
                                               maxChars:(NSUInteger)maxChars
                                        maxHeightBudget:(CGFloat)maxHeightBudget {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];

    CGFloat codeFontSize     = round(fmax(11.0, cfg.fontSize * 0.86));
    CTFontRef bodyFont       = K93CreateFont(cfg.fontFamily, cfg.fontSize, NO, NO);
    CTFontRef boldFont       = NULL;
    CTFontRef italicFont     = NULL;
    CTFontRef boldItalicFont = NULL;
    CTFontRef codeFont       = NULL;
    CTFontRef headingFonts[6] = { NULL, NULL, NULL, NULL, NULL, NULL };

    CTTextAlignment bodyAlign = (cfg.alignment == K93TextAlignmentJustified)
        ? kCTTextAlignmentJustified
        : kCTTextAlignmentLeft;

    /* Snap vertical line heights to integer 1x physical pixels for 132 PPI crispness */
    CGFloat bodySnappedLH = K93SnappedLineHeight(cfg.fontSize, cfg.lineHeight);
    CGFloat codeSnappedLH = K93SnappedLineHeight(codeFontSize, 1.25);

    BOOL overridePub = cfg.overridePublisherStyles;
    CGFloat bodyParaSpacing = cfg.fontSize * fmin(1.2, fmax(0.0, cfg.paragraphSpacing));
    CGFloat bodyFirstIndent = fmin(48.0, fmax(0.0, cfg.firstLineIndent));

    CTParagraphStyleRef bodyPara   = K93CreateParagraphStyle(bodyAlign, bodySnappedLH, cfg.lineHeight, bodyParaSpacing, 0.0, bodyFirstIndent, 0.0, 0.0);
    CTParagraphStyleRef quotePara  = overridePub
        ? K93CreateParagraphStyle(bodyAlign, bodySnappedLH, cfg.lineHeight, bodyParaSpacing, 0.0, bodyFirstIndent + 14.0, 14.0, -8.0)
        : K93CreateParagraphStyle(kCTTextAlignmentLeft, bodySnappedLH, cfg.lineHeight, fmax(bodyParaSpacing, cfg.fontSize * 0.45), cfg.fontSize * 0.25, 22.0, 22.0, -12.0);
    CTParagraphStyleRef listPara   = overridePub
        ? K93CreateParagraphStyle(bodyAlign, bodySnappedLH, cfg.lineHeight, bodyParaSpacing, 0.0, 12.0, 24.0, 0.0)
        : K93CreateParagraphStyle(kCTTextAlignmentLeft, bodySnappedLH, cfg.lineHeight, fmin(bodyParaSpacing, cfg.fontSize * 0.35), 0.0, 12.0, 26.0, 0.0);
    CTParagraphStyleRef codePara   = K93CreateParagraphStyle(kCTTextAlignmentLeft, codeSnappedLH, 1.25, cfg.fontSize * 0.65, cfg.fontSize * 0.3, 12.0, 12.0, -12.0);
    CTParagraphStyleRef centerPara = K93CreateParagraphStyle(kCTTextAlignmentCenter, 0.0, 1.15, cfg.fontSize * 0.7, cfg.fontSize * 0.4, 0.0, 0.0, 0.0);

    /*
     * Apply full >=6-char soft hyphenation when typography benefits most (Justified or 2-Column).
     * In 1-column ragged-right (Left) mode, skip per-word hyphenation to preserve natural ragged-right
     * typography and keep iPad 2 (A5) cold/warm Page-1 latencies well under 250ms / 80ms.
     */
    BOOL shouldHyphenateLayout = (cfg.hyphenationEnabled &&
                                  (cfg.alignment == K93TextAlignmentJustified ||
                                   [cfg resolvedColumnCount] >= 2));
    K93HyphenatorContext hyphenCtx = { NULL, NO, NO };
    if (shouldHyphenateLayout) {
        NSString *locId = [self resolvedHyphenationLocaleForChapter:chapter];
        hyphenCtx = K93AcquireHyphenatorContext(locId);
    }

    CGFloat estHeight = 0.0;
    CGFloat approxCharsPerLine = fmax(24.0, contentSize.width / fmax(6.5, cfg.fontSize * 0.50));

    for (K93TextBlock *block in chapter.blocks) {
        if (maxChars > 0 && (out.length >= maxChars || (maxHeightBudget > 0.0 && estHeight >= maxHeightBudget))) {
            break;
        }
        if (block.type == K93TextBlockImage && block.imageHref.length > 0) {
            CGSize imgSize = [self measureImageSizeForHref:block.imageHref
                                                  maxWidth:contentSize.width
                                                 maxHeight:fmin(contentSize.height * 0.55, 340.0)];

            K93ImageAttachmentInfo *info = [[K93ImageAttachmentInfo alloc] init];
            info.href = block.imageHref;
            info.altText = block.imageAlt ?: @"";
            info.width = imgSize.width;
            info.height = imgSize.height;

            CTRunDelegateCallbacks cbs;
            cbs.version = kCTRunDelegateCurrentVersion;
            cbs.dealloc = NULL;
            cbs.getAscent = K93ImgDelegateGetAscent;
            cbs.getDescent = K93ImgDelegateGetDescent;
            cbs.getWidth = K93ImgDelegateGetWidth;

            CTRunDelegateRef delegate = CTRunDelegateCreate(&cbs, (__bridge void *)info);
            unichar objChar = 0xFFFC;
            NSString *placeholder = [NSString stringWithCharacters:&objChar length:1];
            NSMutableAttributedString *imgStr = [[NSMutableAttributedString alloc] initWithString:[placeholder stringByAppendingString:@"\n"]];
            [imgStr addAttribute:(id)kCTParagraphStyleAttributeName value:(__bridge id)centerPara range:NSMakeRange(0, imgStr.length)];
            [imgStr addAttribute:kK93BlockTypeAttr value:@(K93TextBlockImage) range:NSMakeRange(0, imgStr.length)];
            if (delegate != NULL) {
                [imgStr addAttribute:(id)kCTRunDelegateAttributeName value:(__bridge id)delegate range:NSMakeRange(0, 1)];
                CFRelease(delegate);
            }
            /* kK93ImageInfoAttr retains info for the exact lifetime of imgStr/out */
            [imgStr addAttribute:kK93ImageInfoAttr value:info range:NSMakeRange(0, 1)];
            [out appendAttributedString:imgStr];
            if (maxHeightBudget > 0.0) {
                estHeight += imgSize.height + round(cfg.fontSize * 1.1);
            }
            continue;
        }

        if (block.type == K93TextBlockHorizontalRule) {
            NSMutableAttributedString *hr = [[NSMutableAttributedString alloc] initWithString:@"\u200B\n"];
            [hr addAttribute:(id)kCTFontAttributeName value:(__bridge id)bodyFont range:NSMakeRange(0, hr.length)];
            [hr addAttribute:(id)kCTParagraphStyleAttributeName value:(__bridge id)centerPara range:NSMakeRange(0, hr.length)];
            [hr addAttribute:kK93BlockTypeAttr value:@(K93TextBlockHorizontalRule) range:NSMakeRange(0, hr.length)];
            [out appendAttributedString:hr];
            if (maxHeightBudget > 0.0) {
                estHeight += bodySnappedLH + round(cfg.fontSize * 1.1);
            }
            continue;
        }

        if (block.text.length == 0) continue;

        NSString *prefix = @"";
        if (block.type == K93TextBlockListItem) {
            prefix = (block.listOrdinal > 0)
                ? [NSString stringWithFormat:@"%ld. ", (long)block.listOrdinal]
                : @"- ";
        }

        NSString *blockText = block.text;
        if (maxChars > 0 && out.length + blockText.length > maxChars + 512U) {
            NSUInteger targetCut = (maxChars > out.length ? (maxChars - out.length) : 0U) + 256U;
            if (targetCut < blockText.length) {
                NSRange ws = [blockText rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]
                                                        options:0
                                                          range:NSMakeRange(targetCut, MIN((NSUInteger)128U, blockText.length - targetCut))];
                NSUInteger cutPos = (ws.location != NSNotFound) ? ws.location : targetCut;
                if (cutPos > 0 && cutPos < blockText.length) {
                    blockText = [blockText substringToIndex:cutPos];
                }
            }
        }

        NSString *renderBlockText = blockText;
        NSUInteger *hyBreaks = NULL;
        NSUInteger hyBreakCount = 0;
        BOOL allowHyphenation = ((hyphenCtx.cfLocale != NULL || hyphenCtx.polishFallback) &&
                                 (block.type == K93TextBlockParagraph ||
                                  block.type == K93TextBlockBlockquote ||
                                  block.type == K93TextBlockListItem));
        if (allowHyphenation && blockText.length >= 6) {
            renderBlockText = K93SoftHyphenateStringWithContext(blockText,
                                                                hyphenCtx,
                                                                6,
                                                                NULL,
                                                                &hyBreaks,
                                                                &hyBreakCount);
        }

        NSString *fullStr = [[prefix stringByAppendingString:renderBlockText] stringByAppendingString:@"\n"];
        NSMutableAttributedString *blkAttr = [[NSMutableAttributedString alloc] initWithString:fullStr];
        NSRange fullRange = NSMakeRange(0, blkAttr.length);

        CTFontRef blkFont = bodyFont;
        CTParagraphStyleRef blkPara = bodyPara;
        CTParagraphStyleRef ownedHeadingPara = NULL;
        UIColor *blkColor = cfg.textColor;
        CGFloat blkEstLineH = bodySnappedLH;
        CGFloat blkEstSpacing = round(bodyParaSpacing);

        if (block.type >= K93TextBlockHeading1 && block.type <= K93TextBlockHeading6) {
            NSInteger lvl = (NSInteger)(block.type - K93TextBlockHeading1);
            if (lvl < 0) lvl = 0;
            if (lvl > 5) lvl = 5;
            CGFloat mult = overridePub
                ? ((lvl == 0) ? 1.24 : ((lvl == 1) ? 1.16 : 1.08))
                : ((lvl == 0) ? 1.50 : ((lvl == 1) ? 1.32 : ((lvl == 2) ? 1.18 : 1.08)));
            CGFloat headSize = round(cfg.fontSize * mult);
            CGFloat headSnappedLH = K93SnappedLineHeight(headSize, 1.20);
            if (headingFonts[lvl] == NULL) {
                headingFonts[lvl] = K93CreateFont(cfg.fontFamily, headSize, YES, NO);
            }
            CGFloat headBefore = (out.length > 0 ? cfg.fontSize * (overridePub ? 0.55 : 0.9) : 0.0);
            CGFloat headAfter = overridePub ? fmax(bodyParaSpacing, cfg.fontSize * 0.35) : (cfg.fontSize * 0.65);
            ownedHeadingPara = K93CreateParagraphStyle(kCTTextAlignmentLeft, headSnappedLH, 1.20, headAfter,
                                                       headBefore, 0, 0, 0);
            blkFont = headingFonts[lvl];
            blkPara = ownedHeadingPara;
            blkEstLineH = headSnappedLH;
            blkEstSpacing = round(headAfter) + round(headBefore);
        } else if (block.type == K93TextBlockBlockquote) {
            if (!overridePub) {
                if (italicFont == NULL) {
                    italicFont = K93CreateFont(cfg.fontFamily, cfg.fontSize, NO, YES);
                }
                blkFont = italicFont;
                blkColor = cfg.mutedTextColor ?: cfg.textColor;
                blkEstSpacing = round(fmax(bodyParaSpacing, cfg.fontSize * 0.45)) + round(cfg.fontSize * 0.25);
            } else {
                blkFont = bodyFont;
                blkColor = cfg.textColor;
                blkEstSpacing = round(bodyParaSpacing);
            }
            blkPara = quotePara;
        } else if (block.type == K93TextBlockListItem) {
            blkPara = listPara;
            blkEstSpacing = round(overridePub ? bodyParaSpacing : fmin(bodyParaSpacing, cfg.fontSize * 0.35));
        } else if (block.type == K93TextBlockCodeBlock) {
            if (codeFont == NULL) {
                codeFont = K93CreateFont(@"Courier", codeFontSize, NO, NO);
            }
            blkFont = codeFont;
            blkPara = codePara;
            blkEstLineH = codeSnappedLH;
            blkEstSpacing = round(cfg.fontSize * 0.65) + round(cfg.fontSize * 0.30);
        }

        [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)blkFont range:fullRange];
        [blkAttr addAttribute:(id)kCTForegroundColorAttributeName value:(id)blkColor.CGColor range:fullRange];
        [blkAttr addAttribute:(id)kCTParagraphStyleAttributeName value:(__bridge id)blkPara range:fullRange];
        [blkAttr addAttribute:kK93BlockTypeAttr value:@(block.type) range:fullRange];

        NSUInteger prefLen = prefix.length;
        for (K93InlineSpan *sp in block.spans) {
            NSUInteger origLoc = sp.range.location;
            NSUInteger origEnd = NSMaxRange(sp.range);
            if (origLoc >= blockText.length) continue;
            if (origEnd > blockText.length) origEnd = blockText.length;
            if (origEnd <= origLoc) continue;

            NSUInteger mappedLoc = origLoc;
            NSUInteger mappedEnd = origEnd;
            if (hyBreaks != NULL && hyBreakCount > 0) {
                mappedLoc = origLoc + K93CountBreaksBeforeOffset(origLoc, hyBreaks, hyBreakCount, YES);
                mappedEnd = origEnd + K93CountBreaksBeforeOffset(origEnd, hyBreaks, hyBreakCount, NO);
            }

            NSUInteger loc = prefLen + mappedLoc;
            if (loc >= blkAttr.length) continue;
            NSUInteger endPos = MIN(prefLen + mappedEnd, blkAttr.length);
            if (endPos <= loc) continue;
            NSRange r = NSMakeRange(loc, endPos - loc);

            if (sp.style & K93InlineStyleCode) {
                if (codeFont == NULL) codeFont = K93CreateFont(@"Courier", codeFontSize, NO, NO);
                [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)codeFont range:r];
            } else if ((sp.style & K93InlineStyleBold) && (sp.style & K93InlineStyleItalic)) {
                if (boldItalicFont == NULL) boldItalicFont = K93CreateFont(cfg.fontFamily, cfg.fontSize, YES, YES);
                [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)boldItalicFont range:r];
            } else if (sp.style & K93InlineStyleBold) {
                if (boldFont == NULL) boldFont = K93CreateFont(cfg.fontFamily, cfg.fontSize, YES, NO);
                [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)boldFont range:r];
            } else if (sp.style & K93InlineStyleItalic) {
                if (italicFont == NULL) italicFont = K93CreateFont(cfg.fontFamily, cfg.fontSize, NO, YES);
                [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)italicFont range:r];
            }

            if (!overridePub && (sp.style & K93InlineStyleUnderline)) {
                [blkAttr addAttribute:(id)kCTUnderlineStyleAttributeName value:@(kCTUnderlineStyleSingle) range:r];
                if (sp.linkHref.length > 0 && cfg.accentColor != nil) {
                    [blkAttr addAttribute:(id)kCTForegroundColorAttributeName value:(id)cfg.accentColor.CGColor range:r];
                }
            }
        }

        if (hyBreaks != NULL) {
            free(hyBreaks);
            hyBreaks = NULL;
        }

        [out appendAttributedString:blkAttr];
        if (maxHeightBudget > 0.0) {
            CGFloat linesInBlock = fmax(1.0, floor((CGFloat)(prefLen + blockText.length) / approxCharsPerLine));
            estHeight += linesInBlock * blkEstLineH + blkEstSpacing;
        }

        if (ownedHeadingPara != NULL) CFRelease(ownedHeadingPara);
    }

    K93ReleaseHyphenatorContext(&hyphenCtx);

    if (bodyFont != NULL) CFRelease(bodyFont);
    if (boldFont != NULL) CFRelease(boldFont);
    if (italicFont != NULL) CFRelease(italicFont);
    if (boldItalicFont != NULL) CFRelease(boldItalicFont);
    if (codeFont != NULL) CFRelease(codeFont);
    for (int i = 0; i < 6; i++) {
        if (headingFonts[i] != NULL) CFRelease(headingFonts[i]);
    }
    CFRelease(bodyPara);
    CFRelease(quotePara);
    CFRelease(listPara);
    CFRelease(codePara);
    CFRelease(centerPara);

    if (out.length == 0) {
        return [[NSAttributedString alloc] initWithString:@" "];
    }
    return out;
}

#pragma mark - Per-Chapter Prefix Sum & Single-Chapter Pagination

- (void)rebuildPrefixSumsLocked {
    NSUInteger count = self.chapterPageCounts.count;
    [self.chapterPageOffsets removeAllObjects];
    [self.chapterCharStarts removeAllObjects];

    NSInteger pageAcc = 0;
    NSInteger charAcc = 0;
    NSInteger doneChapters = 0;

    for (NSUInteger i = 0; i < count; i++) {
        [self.chapterPageOffsets addObject:@(pageAcc)];
        [self.chapterCharStarts addObject:@(charAcc)];
        NSInteger pc = MAX(1, self.chapterPageCounts[i].integerValue);
        NSInteger cc = MAX(1, self.chapterCharCounts[i].integerValue);
        pageAcc += pc;
        charAcc += cc;
        if (i < self.chapterPaginated.count && self.chapterPaginated[i].boolValue) {
            doneChapters++;
        }
    }

    self.totalPageCount = pageAcc;
    self.totalCharacterCount = charAcc;
    self.paginatedChapterCount = doneChapters;
}

- (NSArray<K93PageSlice *> *)computeSlicesForChapterIndex:(NSInteger)chIdx
                                                   config:(K93TextLayoutConfig *)cfg
                                          outAttrCharCount:(NSInteger *)outCharCount
                                                storeCache:(BOOL)storeCache {
    K93TextChapter *chapter = [self.document ensureChapterLoaded:chIdx];
    if (chapter == nil) {
        if (outCharCount) *outCharCount = 1;
        return @[];
    }

    CGSize vp = [self normalizedViewportForConfig:cfg];
    CGRect bounds = CGRectMake(0, 0, vp.width, vp.height);
    CGRect leftRect = CGRectZero;
    CGRect rightRect = CGRectZero;
    NSInteger colCount = 1;
    [self columnRectsForBounds:bounds config:cfg outLeftRect:&leftRect outRightRect:&rightRect outColumnCount:&colCount];

    CGPathRef leftPath = CGPathCreateWithRect(CGRectMake(0, 0, leftRect.size.width, leftRect.size.height), NULL);
    CGPathRef rightPath = (colCount == 2 && !CGRectIsEmpty(rightRect))
        ? CGPathCreateWithRect(CGRectMake(0, 0, rightRect.size.width, rightRect.size.height), NULL)
        : NULL;

    /* Pass single-column size so inline images fit cleanly inside a column */
    NSAttributedString *attr = [self buildAttributedStringForChapter:chapter
                                                              config:cfg
                                                         contentSize:leftRect.size];
    if (storeCache && attr != nil) {
        [self.chapterAttrCache setObject:attr forKey:@(chIdx) cost:(NSUInteger)(attr.length * 4 + 1024)];
    }

    NSMutableArray<K93PageSlice *> *slices = [NSMutableArray array];
    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)attr);
    CFIndex textLen = (CFIndex)attr.length;
    CFIndex loc = 0;
    NSInteger pageInCh = 0;

    while (loc < textLen) {
        CTFrameRef leftFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(loc, 0), leftPath, NULL);
        CFRange leftVis = CTFrameGetVisibleStringRange(leftFrame);
        CFRelease(leftFrame);

        CFIndex leftStep = (leftVis.length > 0) ? leftVis.length : 1;
        CFIndex rightLoc = loc + leftStep;
        CFIndex rightStep = 0;

        if (colCount == 2 && rightPath != NULL && rightLoc < textLen) {
            /* Reuse the chapter's existing CTFramesetterRef seamlessly from left column to right column */
            CTFrameRef rightFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(rightLoc, 0), rightPath, NULL);
            CFRange rightVis = CTFrameGetVisibleStringRange(rightFrame);
            CFRelease(rightFrame);
            rightStep = (rightVis.length > 0) ? rightVis.length : 1;
        }

        CFIndex totalStep = leftStep + rightStep;

        K93PageSlice *slice = [[K93PageSlice alloc] init];
        slice.globalPageIndex = pageInCh; /* adjusted dynamically on read */
        slice.chapterIndex = chIdx;
        slice.pageIndexInChapter = pageInCh++;
        slice.columnCount = colCount;
        slice.leftColumnRange = NSMakeRange((NSUInteger)loc, (NSUInteger)leftStep);
        slice.rightColumnRange = NSMakeRange((NSUInteger)rightLoc, (NSUInteger)rightStep);
        slice.attributedRange = NSMakeRange((NSUInteger)loc, (NSUInteger)totalStep);
        slice.globalCharOffset = (NSInteger)loc; /* adjusted dynamically on read */
        slice.globalCharLength = (NSInteger)totalStep;
        slice.chapterTitle = chapter.title ?: @"";
        [slices addObject:slice];

        loc += totalStep;
    }

    if (framesetter != NULL) CFRelease(framesetter);
    if (leftPath != NULL) CGPathRelease(leftPath);
    if (rightPath != NULL) CGPathRelease(rightPath);

    if (slices.count == 0) {
        K93PageSlice *emptySlice = [[K93PageSlice alloc] init];
        emptySlice.globalPageIndex = 0;
        emptySlice.chapterIndex = chIdx;
        emptySlice.pageIndexInChapter = 0;
        emptySlice.columnCount = colCount;
        emptySlice.leftColumnRange = NSMakeRange(0, 0);
        emptySlice.rightColumnRange = NSMakeRange(0, 0);
        emptySlice.attributedRange = NSMakeRange(0, 0);
        emptySlice.globalCharOffset = 0;
        emptySlice.globalCharLength = 0;
        emptySlice.chapterTitle = chapter.title ?: @"";
        [slices addObject:emptySlice];
    }

    if (outCharCount) *outCharCount = MAX(1, (NSInteger)textLen);
    return slices;
}

- (BOOL)paginateChapterIndex:(NSInteger)chIdx
                      config:(K93TextLayoutConfig *)cfg
          expectedGeneration:(NSUInteger)expectedGen
                  storeCache:(BOOL)storeCache {
    @synchronized(self) {
        if (expectedGen != _generation) return NO;
        if (chIdx < 0 || (NSUInteger)chIdx >= self.chapterPaginated.count) return NO;
        if (self.chapterPaginated[(NSUInteger)chIdx].boolValue) return YES;
    }

    NSInteger charCount = 1;
    NSArray<K93PageSlice *> *slices = [self computeSlicesForChapterIndex:chIdx
                                                                  config:cfg
                                                        outAttrCharCount:&charCount
                                                              storeCache:storeCache];

    @synchronized(self) {
        if (expectedGen != _generation) return NO;
        if (chIdx < 0 || (NSUInteger)chIdx >= self.chapterPaginated.count) return NO;
        self.chapterSlices[(NSUInteger)chIdx] = slices;
        self.chapterPageCounts[(NSUInteger)chIdx] = @((NSInteger)slices.count);
        self.chapterCharCounts[(NSUInteger)chIdx] = @(charCount);
        self.chapterPaginated[(NSUInteger)chIdx] = @YES;
        if (self.fastFirstPageChapter == chIdx) {
            [self clearFastFirstPageLocked];
        }
        [self rebuildPrefixSumsLocked];
    }
    return YES;
}

/*
 * Warm-open Page-0 fast single-frame path:
 * Builds only up to 6,144 UTF-16 chars (more than a single iPad page can ever hold)
 * and runs ONE CTFramesetterCreateFrame call (~3 ms on iPad 2!), producing a pixel-identical
 * Page 0 while deferring full chapter slicing until pageInCh >= 1 is requested.
 */
- (void)prepareFastFirstPageForChapter:(NSInteger)chIdx
                                config:(K93TextLayoutConfig *)cfg
                    expectedGeneration:(NSUInteger)expectedGen {
    K93TextChapter *chapter = [self.document ensureChapterLoaded:chIdx];
    if (chapter == nil) return;

    CGSize vp = [self normalizedViewportForConfig:cfg];
    CGRect bounds = CGRectMake(0, 0, vp.width, vp.height);
    CGRect leftRect = CGRectZero;
    CGRect rightRect = CGRectZero;
    NSInteger colCount = 1;
    [self columnRectsForBounds:bounds config:cfg outLeftRect:&leftRect outRightRect:&rightRect outColumnCount:&colCount];

    /* Scale prefix budget tightly to fontSize & column height so CoreText never shapes excess off-page blocks */
    NSUInteger prefixBudget = (cfg.fontSize >= 17.0)
        ? ((colCount == 2) ? 6144U : 3072U)
        : ((colCount == 2) ? 10240U : 5120U);
    CGFloat bodySnappedLH = K93SnappedLineHeight(cfg.fontSize, cfg.lineHeight);
    CGFloat heightBudget = leftRect.size.height * (colCount == 2 ? 2.45 : 1.35) + bodySnappedLH * 4.0;
    NSAttributedString *prefixAttr = [self buildAttributedStringForChapter:chapter
                                                                    config:cfg
                                                               contentSize:leftRect.size
                                                                  maxChars:prefixBudget
                                                           maxHeightBudget:heightBudget];

    CGRect leftCTRect = CGRectMake(leftRect.origin.x,
                                   vp.height - CGRectGetMaxY(leftRect),
                                   leftRect.size.width,
                                   leftRect.size.height);
    CGRect rightCTRect = (colCount == 2 && !CGRectIsEmpty(rightRect))
        ? CGRectMake(rightRect.origin.x,
                     vp.height - CGRectGetMaxY(rightRect),
                     rightRect.size.width,
                     rightRect.size.height)
        : CGRectZero;

    CGPathRef leftPath = CGPathCreateWithRect(leftCTRect, NULL);
    CGPathRef rightPath = !CGRectIsEmpty(rightCTRect)
        ? CGPathCreateWithRect(rightCTRect, NULL)
        : NULL;

    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)prefixAttr);
    CTFrameRef leftFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), leftPath, NULL);
    CFRange leftVis = CTFrameGetVisibleStringRange(leftFrame);

    CFIndex textLen = (CFIndex)prefixAttr.length;
    CFIndex leftStep = (leftVis.length > 0) ? leftVis.length : (CFIndex)MIN((NSUInteger)1, prefixAttr.length);
    CFIndex rightStep = 0;
    CTFrameRef rightFrame = NULL;
    if (colCount == 2 && rightPath != NULL && leftStep < textLen) {
        rightFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(leftStep, 0), rightPath, NULL);
        CFRange rightVis = CTFrameGetVisibleStringRange(rightFrame);
        rightStep = (rightVis.length > 0) ? rightVis.length : 1;
    }

    if (framesetter != NULL) CFRelease(framesetter);
    if (leftPath != NULL) CGPathRelease(leftPath);
    if (rightPath != NULL) CGPathRelease(rightPath);

    CFIndex totalStep = leftStep + rightStep;
    K93PageSlice *slice = [[K93PageSlice alloc] init];
    slice.globalPageIndex = 0;
    slice.chapterIndex = chIdx;
    slice.pageIndexInChapter = 0;
    slice.columnCount = colCount;
    slice.leftColumnRange = NSMakeRange(0, (NSUInteger)leftStep);
    slice.rightColumnRange = NSMakeRange((NSUInteger)leftStep, (NSUInteger)rightStep);
    slice.attributedRange = NSMakeRange(0, (NSUInteger)totalStep);
    slice.globalCharOffset = 0;
    slice.globalCharLength = (NSInteger)totalStep;
    slice.chapterTitle = chapter.title ?: @"";

    @synchronized(self) {
        if (expectedGen != _generation) {
            if (leftFrame != NULL) CFRelease(leftFrame);
            if (rightFrame != NULL) CFRelease(rightFrame);
            return;
        }
        [self clearFastFirstPageLocked];
        self.fastFirstPageChapter = chIdx;
        self.fastFirstPageSlice = slice;
        self.fastFirstPageAttr = prefixAttr;
        self.fastFirstPageViewportSize = vp;
        self.fastFirstPageLeftCTRect = leftCTRect;
        self.fastFirstPageRightCTRect = rightCTRect;
        _fastFirstPageLeftFrame = leftFrame;
        _fastFirstPageRightFrame = rightFrame;
    }
}

- (K93ChapterCacheEntry *)buildChapterCacheEntryLocked:(K93TextLayoutConfig *)cfg {
    if (self.attachedBook == nil || self.attachedDatabase == nil || self.attachedBook.bookId <= 0) return nil;
    if (self.chapterPageCounts.count == 0) return nil;

    K93ChapterCacheEntry *entry = [[K93ChapterCacheEntry alloc] init];
    entry.bookId = self.attachedBook.bookId;
    entry.fileMtime = self.attachedBook.fileMtime;
    entry.fileSize = self.attachedBook.fileSize;
    entry.fontKey = [cfg fontCacheKey];
    entry.viewportKey = [cfg viewportCacheKey];
    entry.chapterPageCounts = [self.chapterPageCounts copy];
    entry.totalPages = self.totalPageCount;
    entry.tocJSON = [K93TextDocument serializeTOCToJSON:self.document.tableOfContents];
    entry.updatedAt = [[NSDate date] timeIntervalSince1970];
    return entry;
}

- (NSInteger)estimatedCharsForChapter:(K93TextChapter *)ch {
    if (ch.estimatedCharCount > 0) return (NSInteger)ch.estimatedCharCount;
    if (ch.isLoaded && ch.blocks.count > 0) {
        NSInteger total = 0;
        for (K93TextBlock *b in ch.blocks) {
            total += (NSInteger)b.text.length + 1;
        }
        return MAX(1, total);
    }
    return 2400;
}

- (NSInteger)estimatedPagesForChars:(NSInteger)chars config:(K93TextLayoutConfig *)cfg {
    /* Heuristic chars/page scales inversely with fontSize^2 and proportionally with text area */
    double ratio = 19.0 / fmax(12.0, (double)cfg.fontSize);
    CGSize vp = [self normalizedViewportForConfig:cfg];
    CGRect leftRect = CGRectZero;
    NSInteger colCount = 1;
    [self columnRectsForBounds:CGRectMake(0, 0, vp.width, vp.height)
                        config:cfg
                   outLeftRect:&leftRect
                  outRightRect:NULL
                outColumnCount:&colCount];
    double areaScale = ((double)leftRect.size.width * (double)leftRect.size.height * (double)colCount) / (624.0 * 928.0);
    areaScale = fmax(0.4, fmin(2.2, areaScale));
    double charsPerPage = fmax(360.0, 1700.0 * ratio * ratio * areaScale);
    NSInteger est = (NSInteger)ceil((double)MAX(1, chars) / charsPerPage);
    return MAX(1, est);
}

#pragma mark - Synchronous Full Pagination (v0.2.0 Backwards-Compatible)

- (void)paginateWithConfig:(K93TextLayoutConfig *)config {
    NSUInteger gen = 0;
    K93TextLayoutConfig *cfgCopy = [config copy];
    @synchronized(self) {
        _generation++;
        gen = _generation;
        self.layoutConfig = cfgCopy;
        self.usedChapterCache = NO;
        self.isPaginationComplete = NO;
        [self clearFastFirstPageLocked];
        [self.chapterAttrCache removeAllObjects];
        [self.chapterPageCounts removeAllObjects];
        [self.chapterPageOffsets removeAllObjects];
        [self.chapterCharCounts removeAllObjects];
        [self.chapterCharStarts removeAllObjects];
        [self.chapterPaginated removeAllObjects];
        [self.chapterSlices removeAllObjects];

        NSUInteger count = self.document.chapters.count;
        for (NSUInteger i = 0; i < count; i++) {
            [self.chapterPageCounts addObject:@(1)];
            [self.chapterCharCounts addObject:@(1)];
            [self.chapterPaginated addObject:@NO];
            [self.chapterSlices addObject:[NSNull null]];
        }
    }

    NSUInteger count = self.document.chapters.count;
    for (NSUInteger chIdx = 0; chIdx < count; chIdx++) {
        @autoreleasepool {
            BOOL keepCache = (count <= 6);
            [self paginateChapterIndex:(NSInteger)chIdx config:cfgCopy expectedGeneration:gen storeCache:keepCache];
        }
    }

    K93ChapterCacheEntry *cacheEntry = nil;
    K93Database *dbToPersist = nil;
    @synchronized(self) {
        if (gen == _generation) {
            self.isPaginationComplete = YES;
            [self rebuildPrefixSumsLocked];
            cacheEntry = [self buildChapterCacheEntryLocked:cfgCopy];
            dbToPersist = self.attachedDatabase;
        }
    }
    if (cacheEntry != nil && dbToPersist != nil) {
        [dbToPersist upsertChapterCache:cacheEntry];
    }
}

#pragma mark - Instant-Open Lazy Pagination (v0.3.0)

- (void)updateThemeConfig:(K93TextLayoutConfig *)config {
    if (config == nil) return;
    @synchronized(self) {
        if (self.layoutConfig != nil &&
            [[self.layoutConfig fontCacheKey] isEqualToString:[config fontCacheKey]] &&
            [[self.layoutConfig viewportCacheKey] isEqualToString:[config viewportCacheKey]] &&
            self.chapterPageCounts.count > 0) {
            self.layoutConfig = [config copy];
            [self.chapterAttrCache removeAllObjects];
            [self clearFastFirstPageLocked];
            return;
        }
    }
    [self paginateConfig:config targetChapter:0 startBackgroundAll:YES progressBlock:nil];
}

- (void)paginateConfig:(K93TextLayoutConfig *)config
         targetChapter:(NSInteger)targetChapter
    startBackgroundAll:(BOOL)startBackgroundAll
         progressBlock:(K93PaginatorProgressBlock)progressBlock {
    if (config == nil) return;
    K93TextLayoutConfig *cfgCopy = [config copy];
    NSString *fontKey = [cfgCopy fontCacheKey];
    NSString *viewportKey = [cfgCopy viewportCacheKey];

    /* Consult SQLite v2 chapter_cache before locking */
    K93ChapterCacheEntry *cached = nil;
    K93Book *book = nil;
    K93Database *db = nil;
    @synchronized(self) {
        book = self.attachedBook;
        db = self.attachedDatabase;
    }
    if (book != nil && db != nil && book.bookId > 0) {
        cached = [db chapterCacheForBookId:book.bookId
                                 fileMtime:book.fileMtime
                                  fileSize:book.fileSize
                                   fontKey:fontKey
                               viewportKey:viewportKey];
    }

    NSUInteger gen = 0;
    BOOL cacheHit = NO;
    NSInteger clampedTarget = 0;

    @synchronized(self) {
        _generation++;
        gen = _generation;
        self.layoutConfig = cfgCopy;
        [self clearFastFirstPageLocked];
        [self.chapterAttrCache removeAllObjects];
        [self.chapterPageCounts removeAllObjects];
        [self.chapterPageOffsets removeAllObjects];
        [self.chapterCharCounts removeAllObjects];
        [self.chapterCharStarts removeAllObjects];
        [self.chapterPaginated removeAllObjects];
        [self.chapterSlices removeAllObjects];
        self.usedChapterCache = NO;
        self.isPaginationComplete = NO;

        /* If document is a partial streaming doc (e.g. RTF Chapter 0) and cache has full chapter counts,
         * expand chapter stubs immediately using cached TOC so warm open needs ZERO full-file parse! */
        if (cached != nil && cached.chapterPageCounts.count > 0 &&
            self.document.isPartialDocument &&
            cached.chapterPageCounts.count >= self.document.chapters.count &&
            self.document.chapterLoader != nil) {
            NSArray<K93TOCItem *> *cachedTOC = [K93TextDocument deserializeTOCFromJSON:cached.tocJSON];
            NSMutableDictionary<NSNumber *, NSString *> *titleByCh = [NSMutableDictionary dictionary];
            for (K93TOCItem *it in cachedTOC) {
                if (it.chapterIndex >= 0 && it.title.length > 0 && titleByCh[@(it.chapterIndex)] == nil) {
                    titleByCh[@(it.chapterIndex)] = it.title;
                }
            }

            NSMutableArray<K93TextChapter *> *expanded = [NSMutableArray arrayWithArray:self.document.chapters];
            for (NSUInteger i = expanded.count; i < cached.chapterPageCounts.count; i++) {
                K93TextChapter *stub = [[K93TextChapter alloc] init];
                stub.index = (NSInteger)i;
                stub.href = [NSString stringWithFormat:@"cached-chapter-%lu", (unsigned long)i];
                stub.title = titleByCh[@((NSInteger)i)] ?: [NSString stringWithFormat:@"Part %lu", (unsigned long)(i + 1)];
                stub.blocks = @[];
                stub.isLoaded = NO;
                stub.estimatedCharCount = (NSUInteger)(MAX(1, cached.chapterPageCounts[i].integerValue) * 1800);
                [expanded addObject:stub];
            }
            self.document.chapters = expanded;
            if (cachedTOC.count > self.document.tableOfContents.count) {
                self.document.tableOfContents = cachedTOC;
            }
            self.document.isPartialDocument = NO;
        }

        NSUInteger chCount = self.document.chapters.count;
        if (cached != nil && cached.chapterPageCounts.count == chCount && chCount > 0 && !self.document.isPartialDocument) {
            cacheHit = YES;
            self.usedChapterCache = YES;
            self.isPaginationComplete = YES;
            for (NSUInteger i = 0; i < chCount; i++) {
                NSInteger pc = MAX(1, cached.chapterPageCounts[i].integerValue);
                [self.chapterPageCounts addObject:@(pc)];
                [self.chapterCharCounts addObject:@(pc * 1800)];
                [self.chapterPaginated addObject:@NO];
                [self.chapterSlices addObject:[NSNull null]];
            }
        } else {
            for (NSUInteger i = 0; i < chCount; i++) {
                K93TextChapter *ch = self.document.chapters[i];
                NSInteger estChars = [self estimatedCharsForChapter:ch];
                NSInteger estPages = [self estimatedPagesForChars:estChars config:cfgCopy];
                [self.chapterPageCounts addObject:@(estPages)];
                [self.chapterCharCounts addObject:@(estChars)];
                [self.chapterPaginated addObject:@NO];
                [self.chapterSlices addObject:[NSNull null]];
            }
        }

        if (chCount > 0) {
            clampedTarget = MAX(0, MIN(targetChapter, (NSInteger)chCount - 1));
        }
        [self rebuildPrefixSumsLocked];
    }

    /* Step 1: Synchronously prepare ONLY targetChapter so Page 1 is immediately renderable!
     * On warm cacheHit, we already know exact chapterPageCounts from SQLite v2, so compute ONLY
     * Page 0 via the single-frame fast path (~3 ms on iPad 2!), deferring pages 1..K until turned! */
    if (self.document.chapters.count > 0) {
        @autoreleasepool {
            if (cacheHit) {
                [self prepareFastFirstPageForChapter:clampedTarget config:cfgCopy expectedGeneration:gen];
            } else {
                [self paginateChapterIndex:clampedTarget config:cfgCopy expectedGeneration:gen storeCache:YES];
            }
        }
    }

    /* If warm cache hit, we ALREADY know exact totalPages & chapterPageCounts; no background loop needed! */
    if (cacheHit) {
        NSInteger totPages = self.totalPageCount;
        NSInteger totCh = (NSInteger)self.document.chapters.count;
        if (progressBlock) {
            if ([NSThread isMainThread]) {
                progressBlock(totPages, totCh, totCh, YES);
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    progressBlock(totPages, totCh, totCh, YES);
                });
            }
        }
        return;
    }

    /* If single-chapter non-partial document, we are already 100% complete! */
    if (self.document.chapters.count <= 1 && !self.document.isPartialDocument) {
        K93ChapterCacheEntry *singleEntry = nil;
        K93Database *singleDB = nil;
        @synchronized(self) {
            if (gen == _generation) {
                self.isPaginationComplete = YES;
                singleEntry = [self buildChapterCacheEntryLocked:cfgCopy];
                singleDB = self.attachedDatabase;
            }
        }
        if (singleEntry != nil && singleDB != nil) {
            [singleDB upsertChapterCache:singleEntry];
        }
        NSInteger totPages = self.totalPageCount;
        NSInteger totCh = (NSInteger)self.document.chapters.count;
        if (progressBlock) {
            if ([NSThread isMainThread]) {
                progressBlock(totPages, totCh, totCh, YES);
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    progressBlock(totPages, totCh, totCh, YES);
                });
            }
        }
        return;
    }

    if (!startBackgroundAll) {
        return;
    }

    /* Step 2: Low-priority cancellable background serial pagination for remaining chapters */
    __weak typeof(self) weakSelf = self;
    dispatch_async(_bgQueue, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;

        BOOL (^isCancelled)(void) = ^BOOL {
            @synchronized(s) {
                return (gen != s->_generation);
            }
        };

        if (isCancelled()) return;

        /* First finish streaming partial document (e.g. RTF) if needed */
        if (s.document.isPartialDocument && s.document.backgroundCompleteLoader != nil) {
            s.document.backgroundCompleteLoader(isCancelled, ^(NSArray<K93TextChapter *> *allChapters,
                                                               NSArray<K93TOCItem *> *allTOC,
                                                               BOOL finished) {
                if (isCancelled() || allChapters.count == 0) return;
                @synchronized(s) {
                    if (gen != s->_generation) return;
                    NSUInteger oldCount = s.chapterPageCounts.count;
                    s.document.chapters = allChapters;
                    if (allTOC.count > 0) {
                        s.document.tableOfContents = allTOC;
                    }
                    if (finished) {
                        s.document.isPartialDocument = NO;
                    }
                    for (NSUInteger i = oldCount; i < allChapters.count; i++) {
                        NSInteger estChars = [s estimatedCharsForChapter:allChapters[i]];
                        NSInteger estPages = [s estimatedPagesForChars:estChars config:cfgCopy];
                        [s.chapterPageCounts addObject:@(estPages)];
                        [s.chapterCharCounts addObject:@(estChars)];
                        [s.chapterPaginated addObject:@NO];
                        [s.chapterSlices addObject:[NSNull null]];
                    }
                    [s rebuildPrefixSumsLocked];
                }
            });
        }

        if (isCancelled()) return;

        NSInteger totalCh = 0;
        @synchronized(s) {
            totalCh = (NSInteger)s.document.chapters.count;
        }

        NSInteger sinceLastNotify = 0;
        for (NSInteger chIdx = 0; chIdx < totalCh; chIdx++) {
            if (isCancelled()) return;
            @autoreleasepool {
                /* Do not retain attributed strings for background chapters (keeps Peak RSS ultra-low!) */
                [s paginateChapterIndex:chIdx config:cfgCopy expectedGeneration:gen storeCache:NO];
            }
            sinceLastNotify++;
            if (progressBlock && (sinceLastNotify >= 4 || chIdx == totalCh - 1)) {
                sinceLastNotify = 0;
                NSInteger totP = 0, doneC = 0;
                @synchronized(s) {
                    if (gen != s->_generation) return;
                    totP = s.totalPageCount;
                    doneC = s.paginatedChapterCount;
                }
                BOOL isDone = (chIdx == totalCh - 1);
                if (!isDone) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        progressBlock(totP, doneC, totalCh, NO);
                    });
                }
            }
        }

        if (isCancelled()) return;

        NSInteger finalPages = 0;
        NSInteger finalDone = 0;
        K93ChapterCacheEntry *bgEntry = nil;
        K93Database *bgDB = nil;
        @synchronized(s) {
            if (gen != s->_generation) return;
            s.isPaginationComplete = YES;
            [s rebuildPrefixSumsLocked];
            finalPages = s.totalPageCount;
            finalDone = s.paginatedChapterCount;
            bgEntry = [s buildChapterCacheEntryLocked:cfgCopy];
            bgDB = s.attachedDatabase;
        }
        if (bgEntry != nil && bgDB != nil) {
            [bgDB upsertChapterCache:bgEntry];
        }

        if (progressBlock) {
            dispatch_async(dispatch_get_main_queue(), ^{
                progressBlock(finalPages, finalDone, totalCh, YES);
            });
        }
    });
}

#pragma mark - Unified Lazy Document & Book Openers

+ (K93TextDocument *)loadDocumentAtPath:(NSString *)filePath
                                 format:(K93BookFormat)format
                          targetChapter:(NSInteger)targetChapter
                                  error:(NSError **)error {
    NSInteger ch = MAX(0, targetChapter);
    switch (format) {
        case K93BookFormatEPUB:
            return [K93EPUBParser parseEPUBAtPath:filePath targetChapter:ch error:error];
        case K93BookFormatFB2:
            return [K93FB2Parser parseFB2AtPath:filePath targetChapter:ch error:error];
        case K93BookFormatMOBI:
            return [K93MOBIParser parseMOBIAtPath:filePath targetChapter:ch error:error];
        case K93BookFormatRTF:
            return [K93RTFParser parseRTFAtPath:filePath targetChapter:ch error:error];
        case K93BookFormatHTML:
            return [K93HTMLParser parseHTMLAtPath:filePath targetChapter:ch error:error];
        case K93BookFormatDOCX:
            return [K93DOCXParser parseDOCXAtPath:filePath targetChapter:ch error:error];
        case K93BookFormatMD:
            return [K93MarkupParser parseMarkdownAtPath:filePath targetChapter:ch error:error];
        case K93BookFormatTXT:
        default:
            return [K93MarkupParser parsePlainTextAtPath:filePath targetChapter:ch error:error];
    }
}

+ (instancetype)openBookSyncForTargetChapter:(K93Book *)book
                                    database:(K93Database *)database
                                      config:(K93TextLayoutConfig *)config
                               targetChapter:(NSInteger)targetChapter
                          startBackgroundAll:(BOOL)startBackgroundAll
                                       error:(NSError **)error {
    if (book == nil || book.filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93CoreTextPaginator"
                                         code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Invalid book or empty path" }];
        }
        return nil;
    }

    K93TextDocument *doc = [self loadDocumentAtPath:book.filePath
                                             format:book.format
                                      targetChapter:targetChapter
                                              error:error];
    if (doc == nil) return nil;

    K93CoreTextPaginator *pag = [[K93CoreTextPaginator alloc] initWithDocument:doc];
    [pag attachBook:book database:database];
    [pag paginateConfig:config targetChapter:targetChapter startBackgroundAll:startBackgroundAll progressBlock:nil];
    return pag;
}

+ (void)openBookAsync:(K93Book *)book
             database:(K93Database *)database
               config:(K93TextLayoutConfig *)config
        targetChapter:(NSInteger)targetChapter
           readyBlock:(void (^)(K93CoreTextPaginator *paginator, NSError *error))readyBlock
        progressBlock:(K93PaginatorProgressBlock)progressBlock {
    K93Book *bookCopy = [book copy];
    K93TextLayoutConfig *cfgCopy = [config copy];

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        @autoreleasepool {
            NSError *err = nil;
            K93TextDocument *doc = [self loadDocumentAtPath:bookCopy.filePath
                                                     format:bookCopy.format
                                              targetChapter:targetChapter
                                                      error:&err];
            if (doc == nil) {
                if (readyBlock) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        readyBlock(nil, err);
                    });
                }
                return;
            }

            K93CoreTextPaginator *pag = [[K93CoreTextPaginator alloc] initWithDocument:doc];
            [pag attachBook:bookCopy database:database];
            /* Paginate ONLY targetChapter synchronously on this high-priority queue (starts bg for rest) */
            [pag paginateConfig:cfgCopy
                  targetChapter:targetChapter
             startBackgroundAll:YES
                  progressBlock:progressBlock];

            if (readyBlock) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    readyBlock(pag, nil);
                });
            }
        }
    });
}

#pragma mark - Mapping & Accessors (Lazy On-Demand Pagination)

- (NSInteger)firstGlobalPageIndexForChapter:(NSInteger)chapterIndex {
    @synchronized(self) {
        if (self.chapterPageOffsets.count == 0) return 0;
        NSInteger clamped = MAX(0, MIN(chapterIndex, (NSInteger)self.chapterPageOffsets.count - 1));
        return self.chapterPageOffsets[(NSUInteger)clamped].integerValue;
    }
}

- (NSInteger)pageCountForChapter:(NSInteger)chapterIndex {
    @synchronized(self) {
        if (chapterIndex < 0 || (NSUInteger)chapterIndex >= self.chapterPageCounts.count) return 0;
        return self.chapterPageCounts[(NSUInteger)chapterIndex].integerValue;
    }
}

- (NSInteger)globalPageIndexForChapter:(NSInteger)chapterIndex pageInChapter:(NSInteger)pageInChapter {
    @synchronized(self) {
        if (self.chapterPageOffsets.count == 0) return 0;
        NSInteger clampedCh = MAX(0, MIN(chapterIndex, (NSInteger)self.chapterPageOffsets.count - 1));
        NSInteger base = self.chapterPageOffsets[(NSUInteger)clampedCh].integerValue;
        NSInteger chPages = MAX(1, self.chapterPageCounts[(NSUInteger)clampedCh].integerValue);
        NSInteger clampedP = MAX(0, MIN(pageInChapter, chPages - 1));
        return base + clampedP;
    }
}

- (K93PageSlice *)pageSliceAtIndex:(NSInteger)globalPageIndex {
    if (globalPageIndex < 0) return nil;

    NSInteger targetCh = -1;
    NSInteger pageInCh = 0;
    BOOL needsPaginate = NO;
    NSUInteger gen = 0;
    K93TextLayoutConfig *cfg = nil;

    @synchronized(self) {
        if (self.chapterPageOffsets.count == 0 || globalPageIndex >= self.totalPageCount) {
            return nil;
        }
        /* Binary search chapterPageOffsets for globalPageIndex */
        NSInteger lo = 0;
        NSInteger hi = (NSInteger)self.chapterPageOffsets.count - 1;
        NSInteger best = 0;
        while (lo <= hi) {
            NSInteger mid = lo + (hi - lo) / 2;
            NSInteger off = self.chapterPageOffsets[(NSUInteger)mid].integerValue;
            if (off <= globalPageIndex) {
                best = mid;
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }
        targetCh = best;
        pageInCh = globalPageIndex - self.chapterPageOffsets[(NSUInteger)best].integerValue;
        /* Fast-path hit for warm-opened Page 0 of targetChapter */
        if (pageInCh == 0 && self.fastFirstPageChapter == targetCh && self.fastFirstPageSlice != nil) {
            NSInteger basePage = self.chapterPageOffsets[(NSUInteger)targetCh].integerValue;
            NSInteger baseChar = self.chapterCharStarts[(NSUInteger)targetCh].integerValue;
            K93PageSlice *src = self.fastFirstPageSlice;
            K93PageSlice *out = [[K93PageSlice alloc] init];
            out.globalPageIndex = basePage;
            out.chapterIndex = src.chapterIndex;
            out.pageIndexInChapter = 0;
            out.columnCount = src.columnCount > 0 ? src.columnCount : 1;
            out.leftColumnRange = src.leftColumnRange;
            out.rightColumnRange = src.rightColumnRange;
            out.attributedRange = src.attributedRange;
            out.globalCharOffset = baseChar;
            out.globalCharLength = src.globalCharLength;
            out.chapterTitle = src.chapterTitle;
            return out;
        }
        needsPaginate = !self.chapterPaginated[(NSUInteger)best].boolValue;
        gen = _generation;
        cfg = self.layoutConfig;
    }

    if (needsPaginate && cfg != nil) {
        @autoreleasepool {
            [self paginateChapterIndex:targetCh config:cfg expectedGeneration:gen storeCache:YES];
        }
    }

    @synchronized(self) {
        if (targetCh < 0 || (NSUInteger)targetCh >= self.chapterSlices.count) return nil;
        id obj = self.chapterSlices[(NSUInteger)targetCh];
        if (![obj isKindOfClass:[NSArray class]]) return nil;
        NSArray<K93PageSlice *> *slices = (NSArray<K93PageSlice *> *)obj;
        if (slices.count == 0) return nil;
        NSInteger idx = MAX(0, MIN(pageInCh, (NSInteger)slices.count - 1));
        K93PageSlice *src = slices[(NSUInteger)idx];

        NSInteger basePage = self.chapterPageOffsets[(NSUInteger)targetCh].integerValue;
        NSInteger baseChar = self.chapterCharStarts[(NSUInteger)targetCh].integerValue;

        K93PageSlice *out = [[K93PageSlice alloc] init];
        out.globalPageIndex = basePage + idx;
        out.chapterIndex = src.chapterIndex;
        out.pageIndexInChapter = src.pageIndexInChapter;
        out.columnCount = src.columnCount > 0 ? src.columnCount : 1;
        out.leftColumnRange = src.leftColumnRange;
        out.rightColumnRange = src.rightColumnRange;
        out.attributedRange = src.attributedRange;
        out.globalCharOffset = baseChar + (NSInteger)src.attributedRange.location;
        out.globalCharLength = src.globalCharLength;
        out.chapterTitle = src.chapterTitle;
        return out;
    }
}

- (NSInteger)globalPageIndexForChapter:(NSInteger)chapterIndex charOffsetInChapter:(NSInteger)offset {
    NSInteger clampedCh = 0;
    BOOL needsPaginate = NO;
    NSUInteger gen = 0;
    K93TextLayoutConfig *cfg = nil;

    @synchronized(self) {
        if (self.chapterPageOffsets.count == 0) return 0;
        clampedCh = MAX(0, MIN(chapterIndex, (NSInteger)self.chapterPageOffsets.count - 1));
        if (offset <= 0) {
            return self.chapterPageOffsets[(NSUInteger)clampedCh].integerValue;
        }
        needsPaginate = !self.chapterPaginated[(NSUInteger)clampedCh].boolValue;
        gen = _generation;
        cfg = self.layoutConfig;
    }

    if (needsPaginate && cfg != nil) {
        @autoreleasepool {
            [self paginateChapterIndex:clampedCh config:cfg expectedGeneration:gen storeCache:YES];
        }
    }

    @synchronized(self) {
        NSInteger basePage = self.chapterPageOffsets[(NSUInteger)clampedCh].integerValue;
        id obj = self.chapterSlices[(NSUInteger)clampedCh];
        if (![obj isKindOfClass:[NSArray class]]) return basePage;
        NSArray<K93PageSlice *> *slices = (NSArray<K93PageSlice *> *)obj;
        if (slices.count == 0) return basePage;

        NSInteger lo = 0;
        NSInteger hi = (NSInteger)slices.count - 1;
        NSInteger best = 0;
        while (lo <= hi) {
            NSInteger mid = lo + (hi - lo) / 2;
            K93PageSlice *s = slices[(NSUInteger)mid];
            NSInteger sStart = (NSInteger)s.attributedRange.location;
            NSInteger sEnd = sStart + (NSInteger)s.attributedRange.length;
            if (sStart <= offset) {
                best = mid;
                if (offset < sEnd) return basePage + mid;
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }
        return basePage + best;
    }
}

- (NSInteger)globalPageIndexForGlobalCharOffset:(NSInteger)globalCharOffset {
    if (globalCharOffset <= 0) return 0;

    NSInteger targetCh = 0;
    NSInteger localOffset = 0;
    @synchronized(self) {
        if (self.chapterCharStarts.count == 0) return 0;
        NSInteger lo = 0;
        NSInteger hi = (NSInteger)self.chapterCharStarts.count - 1;
        NSInteger best = 0;
        while (lo <= hi) {
            NSInteger mid = lo + (hi - lo) / 2;
            NSInteger chStart = self.chapterCharStarts[(NSUInteger)mid].integerValue;
            if (chStart <= globalCharOffset) {
                best = mid;
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }
        targetCh = best;
        localOffset = globalCharOffset - self.chapterCharStarts[(NSUInteger)best].integerValue;
    }

    return [self globalPageIndexForChapter:targetCh charOffsetInChapter:localOffset];
}

- (NSInteger)globalCharOffsetForPageIndex:(NSInteger)globalPageIndex {
    K93PageSlice *s = [self pageSliceAtIndex:globalPageIndex];
    return s ? s.globalCharOffset : 0;
}

- (NSAttributedString *)attributedStringForChapter:(NSInteger)chapterIndex {
    if (chapterIndex < 0 || (NSUInteger)chapterIndex >= self.document.chapters.count) {
        return nil;
    }
    NSAttributedString *cached = [self.chapterAttrCache objectForKey:@(chapterIndex)];
    if (cached != nil) {
        return cached;
    }

    K93TextLayoutConfig *cfg = self.layoutConfig;
    if (cfg == nil) return nil;

    K93TextChapter *chapter = [self.document ensureChapterLoaded:chapterIndex];
    if (chapter == nil) return nil;

    CGSize vp = [self normalizedViewportForConfig:cfg];
    CGRect contentRect = [self contentRectForBounds:CGRectMake(0, 0, vp.width, vp.height) config:cfg];
    NSAttributedString *rebuilt = [self buildAttributedStringForChapter:chapter
                                                                 config:cfg
                                                            contentSize:contentRect.size];
    if (rebuilt != nil) {
        [self.chapterAttrCache setObject:rebuilt forKey:@(chapterIndex) cost:(NSUInteger)(rebuilt.length * 4 + 1024)];
    }
    return rebuilt;
}

- (NSString *)excerptForPageIndex:(NSInteger)globalPageIndex maxLength:(NSInteger)maxLength {
    K93PageSlice *s = [self pageSliceAtIndex:globalPageIndex];
    if (s == nil) return @"";
    NSAttributedString *attr = [self attributedStringForChapter:s.chapterIndex];
    if (attr == nil || s.attributedRange.location >= attr.length) return @"";

    NSUInteger len = MIN(s.attributedRange.length, attr.length - s.attributedRange.location);
    NSString *raw = [attr.string substringWithRange:NSMakeRange(s.attributedRange.location, len)];
    NSString *clean = [[[raw stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
                        stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""]
                       stringByReplacingOccurrencesOfString:@"\u00AD" withString:@""];
    clean = [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (maxLength > 0 && (NSInteger)clean.length > maxLength) {
        return [[clean substringToIndex:(NSUInteger)maxLength] stringByAppendingString:@"..."];
    }
    return clean;
}

#pragma mark - Inline Image Loader (Cached & Downsampled)

- (UIImage *)inlineImageForInfo:(K93ImageAttachmentInfo *)info {
    if (info.href.length == 0) return nil;
    UIImage *cached = [self.inlineImageCache objectForKey:info.href];
    if (cached != nil) return cached;

    CGFloat dispScale = [self effectiveDisplayScale];
    NSInteger maxPx = (NSInteger)ceil(fmax(info.width, info.height) * dispScale);
    if (maxPx < 64) maxPx = 320;
    if (maxPx > 1200) maxPx = 1200;

    NSString *sharedKey = [self sharedKeyForHref:info.href maxPx:maxPx];
    UIImage *sharedHit = [[K93CoreTextPaginator sharedInlineImageCache] objectForKey:sharedKey];
    if (sharedHit != nil) {
        NSUInteger cost = (NSUInteger)(sharedHit.size.width * sharedHit.size.height * 4.0);
        [self.inlineImageCache setObject:sharedHit forKey:info.href cost:cost];
        return sharedHit;
    }

    NSData *data = [self.document resourceDataForHref:info.href];
    if (data.length == 0) return nil;

    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (src == NULL) return nil;

    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(maxPx)
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (cgImg == NULL) return nil;

    UIImage *img = [UIImage imageWithCGImage:cgImg];
    CGImageRelease(cgImg);

    NSUInteger cost = (NSUInteger)(img.size.width * img.size.height * 4.0);
    [self.inlineImageCache setObject:img forKey:info.href cost:cost];
    [[K93CoreTextPaginator sharedInlineImageCache] setObject:img forKey:sharedKey cost:cost];
    return img;
}

- (NSArray<NSNumber *> *)levelOneChapterTickFractions {
    NSInteger totPages = self.totalPageCount;
    if (totPages <= 1) return @[];

    NSMutableSet<NSNumber *> *chapterIndices = [NSMutableSet set];
    NSArray<K93TOCItem *> *toc = self.document.tableOfContents;
    if (toc.count > 0) {
        NSInteger minLevel = NSIntegerMax;
        for (K93TOCItem *item in toc) {
            if (item.chapterIndex >= 0 && item.level < minLevel) {
                minLevel = item.level;
            }
        }
        NSInteger targetLevel = (minLevel == NSIntegerMax) ? 0 : minLevel;
        for (K93TOCItem *item in toc) {
            if (item.chapterIndex >= 0 && item.level <= targetLevel) {
                [chapterIndices addObject:@(item.chapterIndex)];
            }
        }
    }

    if (chapterIndices.count == 0 && self.document.chapters.count > 1) {
        for (NSUInteger i = 1; i < self.document.chapters.count; i++) {
            [chapterIndices addObject:@((NSInteger)i)];
        }
    }

    if (chapterIndices.count == 0) return @[];

    NSMutableArray<NSNumber *> *fractions = [NSMutableArray arrayWithCapacity:chapterIndices.count];
    double denom = (double)totPages;
    for (NSNumber *chNum in chapterIndices) {
        NSInteger firstPage = [self firstGlobalPageIndexForChapter:chNum.integerValue];
        if (firstPage <= 0 || firstPage >= totPages) continue;
        double frac = (double)firstPage / denom;
        if (frac > 0.002 && frac < 0.998) {
            [fractions addObject:@(frac)];
        }
    }

    [fractions sortUsingSelector:@selector(compare:)];

    /* Deduplicate ticks closer than 0.25% so chapter boundaries never stack into blobs */
    NSMutableArray<NSNumber *> *clean = [NSMutableArray arrayWithCapacity:fractions.count];
    double lastFrac = -1.0;
    for (NSNumber *fNum in fractions) {
        double f = fNum.doubleValue;
        if (lastFrac < 0.0 || (f - lastFrac) >= 0.0025) {
            [clean addObject:fNum];
            lastFrac = f;
        }
    }
    return clean;
}

#pragma mark - Direct CoreText Page Rendering

- (void)drawColumnFrame:(CTFrameRef)frame
              inContext:(CGContextRef)ctx
                 ctRect:(CGRect)ctRect
               pageAttr:(NSAttributedString *)pageAttr
     chapterSliceOffset:(NSUInteger)pageStartInChapter
           chapterIndex:(NSInteger)chapterIndex
                 config:(K93TextLayoutConfig *)cfg
             highlights:(NSArray<K93Highlight *> *)highlights {
    if (frame == NULL || ctx == NULL) return;

    CFArrayRef lines = CTFrameGetLines(frame);
    CFIndex lineCount = CFArrayGetCount(lines);
    CGPoint *origins = (lineCount > 0) ? (CGPoint *)malloc((size_t)lineCount * sizeof(CGPoint)) : NULL;
    if (origins != NULL) {
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), origins);
    }

    NSUInteger pageEndInChapter = pageStartInChapter + pageAttr.length;
    CGFloat hlAlpha = cfg.isLightTheme ? 0.45 : 0.35;

    for (CFIndex i = 0; i < lineCount && origins != NULL; i++) {
        CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, i);
        CFRange lineRange = CTLineGetStringRange(line);
        CGFloat ascent = 0, descent = 0, leading = 0;
        CTLineGetTypographicBounds(line, &ascent, &descent, &leading);

        CGFloat baseX = ctRect.origin.x + origins[i].x;
        CGFloat baseY = ctRect.origin.y + origins[i].y;
        CGFloat lineH = ascent + descent + fmax(2.0, leading);

        if (lineRange.location >= 0 && (NSUInteger)lineRange.location < pageAttr.length) {
            NSNumber *blkTypeNum = [pageAttr attribute:kK93BlockTypeAttr atIndex:(NSUInteger)lineRange.location effectiveRange:NULL];
            K93TextBlockType blkType = (K93TextBlockType)blkTypeNum.integerValue;

            if (blkType == K93TextBlockCodeBlock && cfg.codeBackgroundColor != nil) {
                CGRect bgRect = CGRectMake(ctRect.origin.x + 4.0, floor(baseY - descent - 2.0),
                                           ctRect.size.width - 8.0, ceil(lineH + 4.0));
                CGContextSetFillColorWithColor(ctx, cfg.codeBackgroundColor.CGColor);
                CGContextFillRect(ctx, bgRect);
            } else if (blkType == K93TextBlockBlockquote && cfg.accentColor != nil) {
                CGRect barRect = CGRectMake(ctRect.origin.x + 8.0, floor(baseY - descent - 2.0),
                                            3.0, ceil(lineH + 4.0));
                CGContextSetFillColorWithColor(ctx, [cfg.accentColor colorWithAlphaComponent:0.55].CGColor);
                CGContextFillRect(ctx, barRect);
            } else if (blkType == K93TextBlockHorizontalRule && cfg.mutedTextColor != nil) {
                CGRect hrRect = CGRectMake(ctRect.origin.x + floor(ctRect.size.width * 0.15),
                                           floor(baseY + ascent * 0.4),
                                           floor(ctRect.size.width * 0.70), 1.0);
                CGContextSetFillColorWithColor(ctx, [cfg.mutedTextColor colorWithAlphaComponent:0.45].CGColor);
                CGContextFillRect(ctx, hrRect);
            }
        }

        if (highlights.count > 0) {
            NSUInteger lineChStart = pageStartInChapter + (NSUInteger)lineRange.location;
            NSUInteger lineChEnd = lineChStart + (NSUInteger)lineRange.length;

            for (K93Highlight *hl in highlights) {
                if (hl.chapterIndex != chapterIndex || hl.charLength <= 0) continue;
                NSUInteger hlStart = (NSUInteger)MAX(0, hl.charOffset);
                NSUInteger hlEnd = hlStart + (NSUInteger)hl.charLength;
                if (hlEnd <= pageStartInChapter || hlStart >= pageEndInChapter) continue;

                NSUInteger ovStart = MAX(lineChStart, hlStart);
                NSUInteger ovEnd = MIN(lineChEnd, hlEnd);
                if (ovStart < ovEnd) {
                    CFIndex relStart = (CFIndex)(ovStart - pageStartInChapter);
                    CFIndex relEnd = (CFIndex)(ovEnd - pageStartInChapter);
                    CGFloat x0 = CTLineGetOffsetForStringIndex(line, relStart, NULL);
                    CGFloat x1 = CTLineGetOffsetForStringIndex(line, relEnd, NULL);
                    CGRect hlRect = CGRectMake(baseX + x0, baseY - descent, fmax(2.0, x1 - x0), ascent + descent);
                    UIColor *hlColor = K93ColorFromHex(hl.colorHex, hlAlpha);
                    CGContextSetFillColorWithColor(ctx, hlColor.CGColor);
                    CGContextFillRect(ctx, hlRect);
                }
            }
        }
    }

    /* Apply exact 6 calibrated 132 PPI 1x CoreText flags immediately before CTFrameDraw */
    K93Configure132PPICoreTextContext(ctx, cfg.isLightTheme);
    CTFrameDraw(frame, ctx);

    for (CFIndex i = 0; i < lineCount && origins != NULL; i++) {
        CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, i);
        CFArrayRef runs = CTLineGetGlyphRuns(line);
        CFIndex runCount = CFArrayGetCount(runs);

        for (CFIndex r = 0; r < runCount; r++) {
            CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, r);
            NSDictionary *attrs = (__bridge NSDictionary *)CTRunGetAttributes(run);
            K93ImageAttachmentInfo *info = attrs[kK93ImageInfoAttr];
            if (info == nil) continue;

            CGFloat ascent = 0, descent = 0, leading = 0;
            double runWidth = CTRunGetTypographicBounds(run, CFRangeMake(0, 0), &ascent, &descent, &leading);
            CFRange runRange = CTRunGetStringRange(run);
            CGFloat xOff = CTLineGetOffsetForStringIndex(line, runRange.location, NULL);

            CGRect imgRect = CGRectMake(floor(ctRect.origin.x + origins[i].x + xOff),
                                        floor(ctRect.origin.y + origins[i].y - descent),
                                        floor((CGFloat)runWidth),
                                        floor(ascent + descent));

            UIImage *img = [self inlineImageForInfo:info];
            if (img != nil && img.CGImage != NULL) {
                CGContextDrawImage(ctx, imgRect, img.CGImage);
            } else {
                CGContextSetStrokeColorWithColor(ctx, cfg.mutedTextColor.CGColor);
                CGContextStrokeRect(ctx, CGRectInset(imgRect, 1.0, 1.0));
            }
        }
    }

    if (origins != NULL) free(origins);
}

- (void)drawPageAtIndex:(NSInteger)globalPageIndex
              inContext:(CGContextRef)ctx
                 bounds:(CGRect)bounds
             highlights:(NSArray<K93Highlight *> *)highlights {
    if (ctx == NULL || self.layoutConfig == nil) return;

    K93TextLayoutConfig *cfg = self.layoutConfig;

    CGContextSaveGState(ctx);
    CGContextSetFillColorWithColor(ctx, cfg.backgroundColor.CGColor);
    CGContextFillRect(ctx, bounds);

    K93PageSlice *slice = [self pageSliceAtIndex:globalPageIndex];
    if (slice == nil) {
        CGContextRestoreGState(ctx);
        return;
    }

    NSAttributedString *chapterAttr = nil;
    CTFrameRef cachedLeftFrame = NULL;
    CTFrameRef cachedRightFrame = NULL;
    CGRect cachedLeftCTRect = CGRectZero;
    CGRect cachedRightCTRect = CGRectZero;
    @synchronized(self) {
        if (slice.pageIndexInChapter == 0 &&
            self.fastFirstPageChapter == slice.chapterIndex &&
            self.fastFirstPageAttr != nil) {
            chapterAttr = self.fastFirstPageAttr;
            if (_fastFirstPageLeftFrame != NULL &&
                fabs(bounds.size.width - self.fastFirstPageViewportSize.width) < 0.5 &&
                fabs(bounds.size.height - self.fastFirstPageViewportSize.height) < 0.5) {
                cachedLeftFrame = (CTFrameRef)CFRetain(_fastFirstPageLeftFrame);
                if (_fastFirstPageRightFrame != NULL) {
                    cachedRightFrame = (CTFrameRef)CFRetain(_fastFirstPageRightFrame);
                }
                cachedLeftCTRect = self.fastFirstPageLeftCTRect;
                cachedRightCTRect = self.fastFirstPageRightCTRect;
            }
        }
    }
    if (cachedLeftFrame != NULL && chapterAttr != nil) {
        CGContextTranslateCTM(ctx, 0.0, bounds.size.height);
        CGContextScaleCTM(ctx, 1.0, -1.0);
        CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);

        [self drawColumnFrame:cachedLeftFrame
                    inContext:ctx
                       ctRect:cachedLeftCTRect
                     pageAttr:chapterAttr
           chapterSliceOffset:0
                 chapterIndex:slice.chapterIndex
                       config:cfg
                   highlights:highlights];
        if (cachedRightFrame != NULL) {
            [self drawColumnFrame:cachedRightFrame
                        inContext:ctx
                           ctRect:cachedRightCTRect
                         pageAttr:chapterAttr
               chapterSliceOffset:0
                     chapterIndex:slice.chapterIndex
                           config:cfg
                       highlights:highlights];
            CFRelease(cachedRightFrame);
        }
        CFRelease(cachedLeftFrame);
        CGContextRestoreGState(ctx);
        return;
    }
    if (cachedLeftFrame != NULL) CFRelease(cachedLeftFrame);
    if (cachedRightFrame != NULL) CFRelease(cachedRightFrame);
    if (chapterAttr == nil) {
        chapterAttr = [self attributedStringForChapter:slice.chapterIndex];
    }
    if (chapterAttr == nil || slice.attributedRange.location >= chapterAttr.length) {
        CGContextRestoreGState(ctx);
        return;
    }

    NSUInteger clampedLen = MIN(slice.attributedRange.length, chapterAttr.length - slice.attributedRange.location);
    NSAttributedString *pageAttr = [chapterAttr attributedSubstringFromRange:NSMakeRange(slice.attributedRange.location, clampedLen)];

    CGRect leftRect = CGRectZero;
    CGRect rightRect = CGRectZero;
    NSInteger colCount = 1;
    [self columnRectsForBounds:bounds config:cfg outLeftRect:&leftRect outRightRect:&rightRect outColumnCount:&colCount];

    CGContextTranslateCTM(ctx, 0.0, bounds.size.height);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);

    CGRect leftCTRect = CGRectMake(leftRect.origin.x,
                                   bounds.size.height - CGRectGetMaxY(leftRect),
                                   leftRect.size.width,
                                   leftRect.size.height);

    CGPathRef leftPath = CGPathCreateWithRect(leftCTRect, NULL);
    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)pageAttr);
    CTFrameRef leftFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), leftPath, NULL);

    [self drawColumnFrame:leftFrame
                inContext:ctx
                   ctRect:leftCTRect
                 pageAttr:pageAttr
       chapterSliceOffset:slice.attributedRange.location
             chapterIndex:slice.chapterIndex
                   config:cfg
               highlights:highlights];

    if (colCount == 2 && !CGRectIsEmpty(rightRect)) {
        CFRange leftVis = CTFrameGetVisibleStringRange(leftFrame);
        CFIndex rightStart = leftVis.length;
        if (rightStart > 0 && rightStart < (CFIndex)pageAttr.length) {
            CGRect rightCTRect = CGRectMake(rightRect.origin.x,
                                            bounds.size.height - CGRectGetMaxY(rightRect),
                                            rightRect.size.width,
                                            rightRect.size.height);
            CGPathRef rightPath = CGPathCreateWithRect(rightCTRect, NULL);
            CTFrameRef rightFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(rightStart, 0), rightPath, NULL);

            [self drawColumnFrame:rightFrame
                        inContext:ctx
                           ctRect:rightCTRect
                         pageAttr:pageAttr
               chapterSliceOffset:slice.attributedRange.location
                     chapterIndex:slice.chapterIndex
                           config:cfg
                       highlights:highlights];

            if (rightFrame != NULL) CFRelease(rightFrame);
            if (rightPath != NULL) CGPathRelease(rightPath);
        }
    }

    if (leftFrame != NULL) CFRelease(leftFrame);
    if (framesetter != NULL) CFRelease(framesetter);
    if (leftPath != NULL) CGPathRelease(leftPath);
    CGContextRestoreGState(ctx);
}

static NSString *K93ExtractWordFromFrameAtPoint(CTFrameRef frame,
                                                CGRect ctRect,
                                                NSString *raw,
                                                CGPoint point,
                                                CGFloat boundsHeight) {
    if (frame == NULL || raw.length == 0) return nil;
    CFArrayRef lines = CTFrameGetLines(frame);
    CFIndex lineCount = CFArrayGetCount(lines);
    if (lineCount <= 0) return nil;

    CGPoint *origins = (CGPoint *)malloc((size_t)lineCount * sizeof(CGPoint));
    if (origins == NULL) return nil;
    CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), origins);

    CGFloat ctTapY = boundsHeight - point.y;
    CGFloat relX = point.x - ctRect.origin.x;
    CGFloat relY = ctTapY - ctRect.origin.y;

    CFIndex bestLine = -1;
    CGFloat bestDist = 28.0;
    for (CFIndex i = 0; i < lineCount; i++) {
        CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, i);
        CGFloat ascent = 0.0, descent = 0.0, leading = 0.0;
        CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
        CGFloat lineY = origins[i].y;
        if (relY >= lineY - descent - 6.0 && relY <= lineY + ascent + 6.0) {
            bestLine = i;
            break;
        }
        CGFloat mid = lineY + (ascent - descent) * 0.5;
        CGFloat dist = fabs(relY - mid);
        if (dist < bestDist) {
            bestDist = dist;
            bestLine = i;
        }
    }

    NSString *matchedWord = nil;
    if (bestLine >= 0) {
        CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, bestLine);
        CGPoint localPt = CGPointMake(relX - origins[bestLine].x, 0.0);
        CFIndex charIdx = CTLineGetStringIndexForPosition(line, localPt);
        if (charIdx != kCFNotFound) {
            NSUInteger idx = (NSUInteger)MAX(0, MIN((NSInteger)raw.length - 1, (NSInteger)charIdx));
            NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
            if (![letters characterIsMember:[raw characterAtIndex:idx]] && idx > 0) {
                if ([letters characterIsMember:[raw characterAtIndex:idx - 1]]) {
                    idx--;
                }
            }
            if ([letters characterIsMember:[raw characterAtIndex:idx]] || [raw characterAtIndex:idx] == 0x00AD) {
                NSUInteger start = idx;
                while (start > 0) {
                    unichar c = [raw characterAtIndex:start - 1];
                    if ([letters characterIsMember:c] || c == '\'' || c == '-' || c == 0x00AD) {
                        start--;
                    } else {
                        break;
                    }
                }
                NSUInteger end = idx + 1;
                while (end < raw.length) {
                    unichar c = [raw characterAtIndex:end];
                    if ([letters characterIsMember:c] || c == '\'' || c == '-' || c == 0x00AD) {
                        end++;
                    } else {
                        break;
                    }
                }
                NSString *candidate = [[raw substringWithRange:NSMakeRange(start, end - start)]
                                       stringByReplacingOccurrencesOfString:@"\u00AD" withString:@""];
                NSCharacterSet *trim = [NSCharacterSet characterSetWithCharactersInString:@"'-"];
                candidate = [candidate stringByTrimmingCharactersInSet:trim];
                if (candidate.length >= 2) {
                    matchedWord = candidate;
                }
            }
        }
    }

    free(origins);
    return matchedWord;
}

- (NSString *)wordAtPoint:(CGPoint)point
            inPageAtIndex:(NSInteger)globalPageIndex
                   bounds:(CGRect)bounds {
    K93TextLayoutConfig *cfg = self.layoutConfig;
    K93PageSlice *slice = [self pageSliceAtIndex:globalPageIndex];
    if (!cfg || !slice) return nil;

    NSAttributedString *chapterAttr = [self attributedStringForChapter:slice.chapterIndex];
    if (!chapterAttr || slice.attributedRange.location >= chapterAttr.length) return nil;

    NSUInteger clampedLen = MIN(slice.attributedRange.length, chapterAttr.length - slice.attributedRange.location);
    if (clampedLen == 0) return nil;
    NSAttributedString *pageAttr = [chapterAttr attributedSubstringFromRange:NSMakeRange(slice.attributedRange.location, clampedLen)];

    CGRect leftRect = CGRectZero;
    CGRect rightRect = CGRectZero;
    NSInteger colCount = 1;
    [self columnRectsForBounds:bounds config:cfg outLeftRect:&leftRect outRightRect:&rightRect outColumnCount:&colCount];

    CGRect leftCTRect = CGRectMake(leftRect.origin.x,
                                   bounds.size.height - CGRectGetMaxY(leftRect),
                                   leftRect.size.width,
                                   leftRect.size.height);

    CGPathRef leftPath = CGPathCreateWithRect(leftCTRect, NULL);
    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)pageAttr);
    CTFrameRef leftFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), leftPath, NULL);

    NSString *matched = nil;
    if (colCount == 2 && !CGRectIsEmpty(rightRect) && point.x >= CGRectGetMinX(rightRect) - 24.0) {
        CFRange leftVis = CTFrameGetVisibleStringRange(leftFrame);
        CFIndex rightStart = leftVis.length;
        if (rightStart > 0 && rightStart < (CFIndex)pageAttr.length) {
            CGRect rightCTRect = CGRectMake(rightRect.origin.x,
                                            bounds.size.height - CGRectGetMaxY(rightRect),
                                            rightRect.size.width,
                                            rightRect.size.height);
            CGPathRef rightPath = CGPathCreateWithRect(rightCTRect, NULL);
            CTFrameRef rightFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(rightStart, 0), rightPath, NULL);
            matched = K93ExtractWordFromFrameAtPoint(rightFrame, rightCTRect, pageAttr.string, point, bounds.size.height);
            if (rightFrame != NULL) CFRelease(rightFrame);
            if (rightPath != NULL) CGPathRelease(rightPath);
        }
    } else {
        matched = K93ExtractWordFromFrameAtPoint(leftFrame, leftCTRect, pageAttr.string, point, bounds.size.height);
    }

    if (leftFrame != NULL) CFRelease(leftFrame);
    if (framesetter != NULL) CFRelease(framesetter);
    if (leftPath != NULL) CGPathRelease(leftPath);
    return matched;
}

- (UIImage *)renderPageToImageAtIndex:(NSInteger)globalPageIndex
                                scale:(CGFloat)scale
                           highlights:(NSArray<K93Highlight *> *)highlights {
    if (self.layoutConfig == nil) return nil;
    CGSize vp = [self normalizedViewportForConfig:self.layoutConfig];
    if (vp.width < 10.0 || vp.height < 10.0) return nil;

    CGFloat effScale = (scale > 0.1) ? scale : 1.0;
    UIGraphicsBeginImageContextWithOptions(vp, YES, effScale);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    [self drawPageAtIndex:globalPageIndex inContext:ctx bounds:CGRectMake(0, 0, vp.width, vp.height) highlights:highlights];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

#pragma mark - Full-Text Search (Lazy-Chapter Aware)

- (NSArray<K93SearchResult *> *)searchText:(NSString *)query maxResults:(NSInteger)maxResults {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return @[];

    NSInteger cap = (maxResults > 0) ? maxResults : 100;
    NSMutableArray<K93SearchResult *> *results = [NSMutableArray array];
    NSUInteger chCount = self.document.chapters.count;

    for (NSUInteger chIdx = 0; chIdx < chCount && (NSInteger)results.count < cap; chIdx++) {
        @autoreleasepool {
            K93TextChapter *ch = [self.document ensureChapterLoaded:(NSInteger)chIdx];
            if (ch == nil) continue;
            NSString *chTitle = ch.title ?: @"";

            /* Build exact chapter string matching attributedString layout so charOffsets align */
            NSMutableString *text = [NSMutableString string];
            for (K93TextBlock *block in ch.blocks) {
                if (block.type == K93TextBlockImage && block.imageHref.length > 0) {
                    [text appendString:@"\uFFFC\n"];
                } else if (block.type == K93TextBlockHorizontalRule) {
                    [text appendString:@"\u200B\n"];
                } else if (block.text.length > 0) {
                    if (block.type == K93TextBlockListItem) {
                        if (block.listOrdinal > 0) {
                            [text appendFormat:@"%ld. ", (long)block.listOrdinal];
                        } else {
                            [text appendString:@"- "];
                        }
                    }
                    [text appendString:block.text];
                    [text appendString:@"\n"];
                }
            }

            NSUInteger searchLoc = 0;
            NSUInteger textLen = text.length;
            while (searchLoc < textLen && (NSInteger)results.count < cap) {
                NSRange found = [text rangeOfString:trimmed
                                            options:NSCaseInsensitiveSearch
                                              range:NSMakeRange(searchLoc, textLen - searchLoc)];
                if (found.location == NSNotFound) break;

                NSUInteger snipStart = (found.location > 36) ? (found.location - 36) : 0;
                NSUInteger snipEnd = MIN(textLen, NSMaxRange(found) + 48);
                NSString *rawSnip = [text substringWithRange:NSMakeRange(snipStart, snipEnd - snipStart)];
                NSString *cleanSnip = [[rawSnip stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
                                       stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];

                K93SearchResult *res = [[K93SearchResult alloc] init];
                res.chapterIndex = (NSInteger)chIdx;
                res.charOffset = (NSInteger)found.location;
                res.matchLength = (NSInteger)found.length;
                res.pageIndex = [self globalPageIndexForChapter:(NSInteger)chIdx charOffsetInChapter:(NSInteger)found.location];
                res.chapterTitle = chTitle;
                res.snippet = [NSString stringWithFormat:@"%@%@%@",
                               (snipStart > 0 ? @"..." : @""),
                               cleanSnip,
                               (snipEnd < textLen ? @"..." : @"")];
                [results addObject:res];

                searchLoc = NSMaxRange(found);
            }
        }
    }
    return results;
}

@end
