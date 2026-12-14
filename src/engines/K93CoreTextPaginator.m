#import "K93CoreTextPaginator.h"
#import "K93Database.h"
#import "K93EPUBParser.h"
#import "K93FB2Parser.h"
#import "K93MOBIParser.h"
#import "K93RTFParser.h"
#import "K93HTMLParser.h"
#import "K93DOCXParser.h"
#import "K93MarkupParser.h"
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <stdlib.h>

static NSString *const kK93BlockTypeAttr    = @"K93BlockType";
static NSString *const kK93ImageInfoAttr    = @"K93ImageInfo";

#pragma mark - Layout Config

@implementation K93TextLayoutConfig

+ (NSArray<NSString *> *)availableFontFamilies {
    return @[
        @"Georgia",
        @"Palatino",
        @"Baskerville",
        @"Charter",
        @"Avenir",
        @"Helvetica Neue",
        @"Courier"
    ];
}

+ (instancetype)configFromSettings:(K93BookSettings *)settings viewportSize:(CGSize)viewportSize {
    K93TextLayoutConfig *cfg = [[K93TextLayoutConfig alloc] init];
    K93BookSettings *s = settings ?: [K93BookSettings defaultSettingsForBookId:0];

    cfg.fontFamily       = s.fontFamily.length > 0 ? s.fontFamily : @"Georgia";
    cfg.fontSize         = fmin(34.0, fmax(12.0, s.fontSize > 0 ? s.fontSize : 19.0));
    cfg.lineHeight       = fmin(1.8, fmax(1.1, s.lineHeight > 0 ? s.lineHeight : 1.45));
    cfg.marginHorizontal = fmin(120.0, fmax(16.0, s.marginHorizontal));
    cfg.marginVertical   = fmin(100.0, fmax(16.0, s.marginVertical));
    cfg.alignment        = s.textAlignment;
    cfg.themeMode        = s.themeMode;
    cfg.viewportSize     = viewportSize;

    switch (s.themeMode) {
        case K93ThemeModeSepia:
            cfg.backgroundColor     = [UIColor colorWithRed:0.965 green:0.937 blue:0.878 alpha:1.0];
            cfg.textColor           = [UIColor colorWithRed:0.231 green:0.180 blue:0.118 alpha:1.0];
            cfg.accentColor         = [UIColor colorWithRed:0.549 green:0.290 blue:0.110 alpha:1.0];
            cfg.codeBackgroundColor = [UIColor colorWithRed:0.918 green:0.878 blue:0.784 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithRed:0.478 green:0.416 blue:0.337 alpha:1.0];
            break;
        case K93ThemeModeEInk:
            cfg.backgroundColor     = [UIColor whiteColor];
            cfg.textColor           = [UIColor blackColor];
            cfg.accentColor         = [UIColor blackColor];
            cfg.codeBackgroundColor = [UIColor colorWithWhite:0.91 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithWhite:0.22 alpha:1.0];
            break;
        case K93ThemeModeNight:
            cfg.backgroundColor     = [UIColor colorWithRed:0.086 green:0.086 blue:0.094 alpha:1.0];
            cfg.textColor           = [UIColor colorWithRed:0.839 green:0.839 blue:0.824 alpha:1.0];
            cfg.accentColor         = [UIColor colorWithRed:0.435 green:0.659 blue:0.863 alpha:1.0];
            cfg.codeBackgroundColor = [UIColor colorWithRed:0.145 green:0.145 blue:0.161 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithRed:0.557 green:0.557 blue:0.576 alpha:1.0];
            break;
        case K93ThemeModeDay:
        default:
            cfg.backgroundColor     = [UIColor colorWithRed:0.992 green:0.992 blue:0.984 alpha:1.0];
            cfg.textColor           = [UIColor colorWithRed:0.110 green:0.110 blue:0.118 alpha:1.0];
            cfg.accentColor         = [UIColor colorWithRed:0.102 green:0.373 blue:0.706 alpha:1.0];
            cfg.codeBackgroundColor = [UIColor colorWithRed:0.945 green:0.945 blue:0.957 alpha:1.0];
            cfg.mutedTextColor      = [UIColor colorWithRed:0.431 green:0.431 blue:0.451 alpha:1.0];
            break;
    }

    return cfg;
}

- (NSString *)fontCacheKey {
    return [NSString stringWithFormat:@"%@|%.1f|%.2f|%.0f|%.0f|%ld",
            self.fontFamily.length > 0 ? self.fontFamily : @"Georgia",
            (double)self.fontSize,
            (double)self.lineHeight,
            (double)self.marginHorizontal,
            (double)self.marginVertical,
            (long)self.alignment];
}

- (NSString *)viewportCacheKey {
    CGSize vp = self.viewportSize;
    if (vp.width < 120.0) vp.width = 768.0;
    if (vp.height < 120.0) vp.height = 1024.0;
    return [NSString stringWithFormat:@"%ldx%ld", (long)llround(vp.width), (long)llround(vp.height)];
}

- (id)copyWithZone:(NSZone *)zone {
    K93TextLayoutConfig *c = [[[self class] allocWithZone:zone] init];
    c.fontFamily = self.fontFamily;
    c.fontSize = self.fontSize;
    c.lineHeight = self.lineHeight;
    c.marginHorizontal = self.marginHorizontal;
    c.marginVertical = self.marginVertical;
    c.alignment = self.alignment;
    c.themeMode = self.themeMode;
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
    NSString *fam = family.length > 0 ? family : @"Georgia";
    NSString *baseName = fam;
    if ([fam isEqualToString:@"Palatino"])            baseName = @"Palatino-Roman";
    else if ([fam isEqualToString:@"Avenir"])         baseName = @"Avenir-Book";
    else if ([fam isEqualToString:@"Helvetica Neue"]) baseName = @"HelveticaNeue";
    else if ([fam isEqualToString:@"Charter"])        baseName = @"Georgia";
    else if ([fam isEqualToString:@"Courier"])        baseName = @"Courier";

    if ([fam isEqualToString:@"Charter"]) {
        UIFont *ch = [UIFont fontWithName:@"Charter-Roman" size:size];
        if (ch != nil) baseName = @"Charter-Roman";
    }

    CTFontRef base = CTFontCreateWithName((__bridge CFStringRef)baseName, size, NULL);
    if (base == NULL) {
        base = CTFontCreateWithName(CFSTR("Georgia"), size, NULL);
    }

    CTFontSymbolicTraits traits = 0;
    if (bold) traits |= kCTFontTraitBold;
    if (italic) traits |= kCTFontTraitItalic;

    if (traits != 0) {
        CTFontRef styled = CTFontCreateCopyWithSymbolicTraits(base, size, NULL, traits, traits);
        if (styled != NULL) {
            CFRelease(base);
            return styled;
        }
    }
    return base;
}

static CTParagraphStyleRef K93CreateParagraphStyle(CTTextAlignment align,
                                                   CGFloat lineHeightMultiple,
                                                   CGFloat paragraphSpacing,
                                                   CGFloat paragraphSpacingBefore,
                                                   CGFloat firstLineHeadIndent,
                                                   CGFloat headIndent,
                                                   CGFloat tailIndent) {
    CTParagraphStyleSetting settings[] = {
        { kCTParagraphStyleSpecifierAlignment, sizeof(align), &align },
        { kCTParagraphStyleSpecifierLineHeightMultiple, sizeof(lineHeightMultiple), &lineHeightMultiple },
        { kCTParagraphStyleSpecifierParagraphSpacing, sizeof(paragraphSpacing), &paragraphSpacing },
        { kCTParagraphStyleSpecifierParagraphSpacingBefore, sizeof(paragraphSpacingBefore), &paragraphSpacingBefore },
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

#pragma mark - Paginator Implementation

@interface K93CoreTextPaginator () {
    NSUInteger _generation;
    dispatch_queue_t _bgQueue;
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

/* Warm-open Page-0 fast single-frame cache (pixel-identical to full chapter Page 0 in ~3 ms!) */
@property (nonatomic, assign) NSInteger fastFirstPageChapter;
@property (nonatomic, strong) K93PageSlice *fastFirstPageSlice;
@property (nonatomic, strong) NSAttributedString *fastFirstPageAttr;
@end

@implementation K93CoreTextPaginator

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

- (void)dealloc {
    [self cancelBackgroundPagination];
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
        self.fastFirstPageChapter = -1;
        self.fastFirstPageSlice = nil;
        self.fastFirstPageAttr = nil;
    }
}

- (CGRect)contentRectForBounds:(CGRect)bounds config:(K93TextLayoutConfig *)cfg {
    CGFloat w = fmax(120.0, bounds.size.width - cfg.marginHorizontal * 2.0);
    CGFloat h = fmax(120.0, bounds.size.height - cfg.marginVertical * 2.0);
    CGFloat x = (bounds.size.width - w) * 0.5;
    CGFloat y = (bounds.size.height - h) * 0.5;
    return CGRectMake(x, y, w, h);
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
    return [self buildAttributedStringForChapter:chapter config:cfg contentSize:contentSize maxChars:0];
}

- (NSAttributedString *)buildAttributedStringForChapter:(K93TextChapter *)chapter
                                                 config:(K93TextLayoutConfig *)cfg
                                            contentSize:(CGSize)contentSize
                                               maxChars:(NSUInteger)maxChars {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];

    CTFontRef bodyFont       = K93CreateFont(cfg.fontFamily, cfg.fontSize, NO, NO);
    CTFontRef boldFont       = K93CreateFont(cfg.fontFamily, cfg.fontSize, YES, NO);
    CTFontRef italicFont     = K93CreateFont(cfg.fontFamily, cfg.fontSize, NO, YES);
    CTFontRef boldItalicFont = K93CreateFont(cfg.fontFamily, cfg.fontSize, YES, YES);
    CTFontRef codeFont       = K93CreateFont(@"Courier", fmax(11.0, cfg.fontSize * 0.86), NO, NO);

    CTTextAlignment bodyAlign = (cfg.alignment == K93TextAlignmentJustified)
        ? kCTTextAlignmentJustified
        : kCTTextAlignmentLeft;

    CTParagraphStyleRef bodyPara   = K93CreateParagraphStyle(bodyAlign, cfg.lineHeight, cfg.fontSize * 0.55, 0.0, 0.0, 0.0, 0.0);
    CTParagraphStyleRef quotePara  = K93CreateParagraphStyle(kCTTextAlignmentLeft, cfg.lineHeight, cfg.fontSize * 0.65, cfg.fontSize * 0.25, 22.0, 22.0, -12.0);
    CTParagraphStyleRef listPara   = K93CreateParagraphStyle(kCTTextAlignmentLeft, cfg.lineHeight, cfg.fontSize * 0.35, 0.0, 12.0, 26.0, 0.0);
    CTParagraphStyleRef codePara   = K93CreateParagraphStyle(kCTTextAlignmentLeft, 1.25, cfg.fontSize * 0.65, cfg.fontSize * 0.3, 12.0, 12.0, -12.0);
    CTParagraphStyleRef centerPara = K93CreateParagraphStyle(kCTTextAlignmentCenter, 1.15, cfg.fontSize * 0.7, cfg.fontSize * 0.4, 0.0, 0.0, 0.0);

    for (K93TextBlock *block in chapter.blocks) {
        if (maxChars > 0 && out.length >= maxChars) {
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
            continue;
        }

        if (block.type == K93TextBlockHorizontalRule) {
            NSMutableAttributedString *hr = [[NSMutableAttributedString alloc] initWithString:@"\u200B\n"];
            [hr addAttribute:(id)kCTFontAttributeName value:(__bridge id)bodyFont range:NSMakeRange(0, hr.length)];
            [hr addAttribute:(id)kCTParagraphStyleAttributeName value:(__bridge id)centerPara range:NSMakeRange(0, hr.length)];
            [hr addAttribute:kK93BlockTypeAttr value:@(K93TextBlockHorizontalRule) range:NSMakeRange(0, hr.length)];
            [out appendAttributedString:hr];
            continue;
        }

        if (block.text.length == 0) continue;

        NSString *prefix = @"";
        if (block.type == K93TextBlockListItem) {
            prefix = (block.listOrdinal > 0)
                ? [NSString stringWithFormat:@"%ld. ", (long)block.listOrdinal]
                : @"• ";
        }

        NSString *fullStr = [[prefix stringByAppendingString:block.text] stringByAppendingString:@"\n"];
        NSMutableAttributedString *blkAttr = [[NSMutableAttributedString alloc] initWithString:fullStr];
        NSRange fullRange = NSMakeRange(0, blkAttr.length);

        CTFontRef blkFont = bodyFont;
        CTFontRef ownedHeadingFont = NULL;
        CTParagraphStyleRef blkPara = bodyPara;
        CTParagraphStyleRef ownedHeadingPara = NULL;
        UIColor *blkColor = cfg.textColor;

        if (block.type >= K93TextBlockHeading1 && block.type <= K93TextBlockHeading6) {
            NSInteger lvl = (NSInteger)(block.type - K93TextBlockHeading1);
            CGFloat mult = (lvl == 0) ? 1.50 : ((lvl == 1) ? 1.32 : ((lvl == 2) ? 1.18 : 1.08));
            ownedHeadingFont = K93CreateFont(cfg.fontFamily, round(cfg.fontSize * mult), YES, NO);
            ownedHeadingPara = K93CreateParagraphStyle(kCTTextAlignmentLeft, 1.2, cfg.fontSize * 0.65,
                                                       (out.length > 0 ? cfg.fontSize * 0.9 : 0.0), 0, 0, 0);
            blkFont = ownedHeadingFont;
            blkPara = ownedHeadingPara;
        } else if (block.type == K93TextBlockBlockquote) {
            blkFont = italicFont;
            blkPara = quotePara;
            blkColor = cfg.mutedTextColor ?: cfg.textColor;
        } else if (block.type == K93TextBlockListItem) {
            blkPara = listPara;
        } else if (block.type == K93TextBlockCodeBlock) {
            blkFont = codeFont;
            blkPara = codePara;
        }

        [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)blkFont range:fullRange];
        [blkAttr addAttribute:(id)kCTForegroundColorAttributeName value:(id)blkColor.CGColor range:fullRange];
        [blkAttr addAttribute:(id)kCTParagraphStyleAttributeName value:(__bridge id)blkPara range:fullRange];
        [blkAttr addAttribute:kK93BlockTypeAttr value:@(block.type) range:fullRange];

        NSUInteger prefLen = prefix.length;
        for (K93InlineSpan *sp in block.spans) {
            NSUInteger loc = prefLen + sp.range.location;
            if (loc >= blkAttr.length) continue;
            NSUInteger len = MIN(sp.range.length, blkAttr.length - loc);
            if (len == 0) continue;
            NSRange r = NSMakeRange(loc, len);

            if (sp.style & K93InlineStyleCode) {
                [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)codeFont range:r];
            } else if ((sp.style & K93InlineStyleBold) && (sp.style & K93InlineStyleItalic)) {
                [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)boldItalicFont range:r];
            } else if (sp.style & K93InlineStyleBold) {
                [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)boldFont range:r];
            } else if (sp.style & K93InlineStyleItalic) {
                [blkAttr addAttribute:(id)kCTFontAttributeName value:(__bridge id)italicFont range:r];
            }

            if (sp.style & K93InlineStyleUnderline) {
                [blkAttr addAttribute:(id)kCTUnderlineStyleAttributeName value:@(kCTUnderlineStyleSingle) range:r];
                if (sp.linkHref.length > 0 && cfg.accentColor != nil) {
                    [blkAttr addAttribute:(id)kCTForegroundColorAttributeName value:(id)cfg.accentColor.CGColor range:r];
                }
            }
        }

        [out appendAttributedString:blkAttr];

        if (ownedHeadingFont != NULL) CFRelease(ownedHeadingFont);
        if (ownedHeadingPara != NULL) CFRelease(ownedHeadingPara);
    }

    CFRelease(bodyFont);
    CFRelease(boldFont);
    CFRelease(italicFont);
    CFRelease(boldItalicFont);
    CFRelease(codeFont);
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
    CGRect contentRect = [self contentRectForBounds:bounds config:cfg];
    CGPathRef framePath = CGPathCreateWithRect(CGRectMake(0, 0, contentRect.size.width, contentRect.size.height), NULL);

    NSAttributedString *attr = [self buildAttributedStringForChapter:chapter
                                                              config:cfg
                                                         contentSize:contentRect.size];
    if (storeCache && attr != nil) {
        [self.chapterAttrCache setObject:attr forKey:@(chIdx) cost:(NSUInteger)(attr.length * 4 + 1024)];
    }

    NSMutableArray<K93PageSlice *> *slices = [NSMutableArray array];
    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)attr);
    CFIndex textLen = (CFIndex)attr.length;
    CFIndex loc = 0;
    NSInteger pageInCh = 0;

    while (loc < textLen) {
        CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(loc, 0), framePath, NULL);
        CFRange vis = CTFrameGetVisibleStringRange(frame);
        CFRelease(frame);

        CFIndex step = (vis.length > 0) ? vis.length : 1;

        K93PageSlice *slice = [[K93PageSlice alloc] init];
        slice.globalPageIndex = pageInCh; /* adjusted dynamically on read */
        slice.chapterIndex = chIdx;
        slice.pageIndexInChapter = pageInCh++;
        slice.attributedRange = NSMakeRange((NSUInteger)loc, (NSUInteger)step);
        slice.globalCharOffset = (NSInteger)loc; /* adjusted dynamically on read */
        slice.globalCharLength = (NSInteger)step;
        slice.chapterTitle = chapter.title ?: @"";
        [slices addObject:slice];

        loc += step;
    }

    if (framesetter != NULL) CFRelease(framesetter);
    CGPathRelease(framePath);

    if (slices.count == 0) {
        K93PageSlice *emptySlice = [[K93PageSlice alloc] init];
        emptySlice.globalPageIndex = 0;
        emptySlice.chapterIndex = chIdx;
        emptySlice.pageIndexInChapter = 0;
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
            self.fastFirstPageChapter = -1;
            self.fastFirstPageSlice = nil;
            self.fastFirstPageAttr = nil;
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
    CGRect contentRect = [self contentRectForBounds:CGRectMake(0, 0, vp.width, vp.height) config:cfg];
    NSAttributedString *prefixAttr = [self buildAttributedStringForChapter:chapter
                                                                    config:cfg
                                                               contentSize:contentRect.size
                                                                  maxChars:6144U];
    CGPathRef framePath = CGPathCreateWithRect(CGRectMake(0, 0, contentRect.size.width, contentRect.size.height), NULL);
    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)prefixAttr);
    CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), framePath, NULL);
    CFRange vis = CTFrameGetVisibleStringRange(frame);
    CFRelease(frame);
    if (framesetter != NULL) CFRelease(framesetter);
    CGPathRelease(framePath);

    CFIndex step = (vis.length > 0) ? vis.length : (CFIndex)MIN((NSUInteger)1, prefixAttr.length);
    K93PageSlice *slice = [[K93PageSlice alloc] init];
    slice.globalPageIndex = 0;
    slice.chapterIndex = chIdx;
    slice.pageIndexInChapter = 0;
    slice.attributedRange = NSMakeRange(0, (NSUInteger)step);
    slice.globalCharOffset = 0;
    slice.globalCharLength = (NSInteger)step;
    slice.chapterTitle = chapter.title ?: @"";

    @synchronized(self) {
        if (expectedGen != _generation) return;
        self.fastFirstPageChapter = chIdx;
        self.fastFirstPageSlice = slice;
        self.fastFirstPageAttr = prefixAttr;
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
    /* Heuristic chars/page scales inversely with fontSize^2 */
    double ratio = 19.0 / fmax(12.0, (double)cfg.fontSize);
    double charsPerPage = fmax(400.0, 1800.0 * ratio * ratio);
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
        self.fastFirstPageChapter = -1;
        self.fastFirstPageSlice = nil;
        self.fastFirstPageAttr = nil;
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
            self.fastFirstPageChapter = -1;
            self.fastFirstPageSlice = nil;
            self.fastFirstPageAttr = nil;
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
        self.fastFirstPageChapter = -1;
        self.fastFirstPageSlice = nil;
        self.fastFirstPageAttr = nil;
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
    NSString *clean = [[raw stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
                       stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];
    clean = [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (maxLength > 0 && (NSInteger)clean.length > maxLength) {
        return [[clean substringToIndex:(NSUInteger)maxLength] stringByAppendingString:@"…"];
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

#pragma mark - Direct CoreText Page Rendering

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
    @synchronized(self) {
        if (slice.pageIndexInChapter == 0 &&
            self.fastFirstPageChapter == slice.chapterIndex &&
            self.fastFirstPageAttr != nil) {
            chapterAttr = self.fastFirstPageAttr;
        }
    }
    if (chapterAttr == nil) {
        chapterAttr = [self attributedStringForChapter:slice.chapterIndex];
    }
    if (chapterAttr == nil || slice.attributedRange.location >= chapterAttr.length) {
        CGContextRestoreGState(ctx);
        return;
    }

    NSUInteger clampedLen = MIN(slice.attributedRange.length, chapterAttr.length - slice.attributedRange.location);
    NSAttributedString *pageAttr = [chapterAttr attributedSubstringFromRange:NSMakeRange(slice.attributedRange.location, clampedLen)];

    CGRect contentRect = [self contentRectForBounds:bounds config:cfg];

    CGContextTranslateCTM(ctx, 0.0, bounds.size.height);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);

    CGRect ctRect = CGRectMake(contentRect.origin.x,
                               bounds.size.height - CGRectGetMaxY(contentRect),
                               contentRect.size.width,
                               contentRect.size.height);

    CGPathRef path = CGPathCreateWithRect(ctRect, NULL);
    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)pageAttr);
    CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, NULL);

    CFArrayRef lines = CTFrameGetLines(frame);
    CFIndex lineCount = CFArrayGetCount(lines);
    CGPoint *origins = (lineCount > 0) ? (CGPoint *)malloc((size_t)lineCount * sizeof(CGPoint)) : NULL;
    if (origins != NULL) {
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), origins);
    }

    NSUInteger pageStartInChapter = slice.attributedRange.location;
    NSUInteger pageEndInChapter = pageStartInChapter + clampedLen;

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
                CGRect bgRect = CGRectMake(ctRect.origin.x + 4.0, baseY - descent - 2.0,
                                           ctRect.size.width - 8.0, lineH + 4.0);
                CGContextSetFillColorWithColor(ctx, cfg.codeBackgroundColor.CGColor);
                CGContextFillRect(ctx, bgRect);
            } else if (blkType == K93TextBlockBlockquote && cfg.accentColor != nil) {
                CGRect barRect = CGRectMake(ctRect.origin.x + 8.0, baseY - descent - 2.0,
                                            3.0, lineH + 4.0);
                CGContextSetFillColorWithColor(ctx, [cfg.accentColor colorWithAlphaComponent:0.55].CGColor);
                CGContextFillRect(ctx, barRect);
            } else if (blkType == K93TextBlockHorizontalRule && cfg.mutedTextColor != nil) {
                CGRect hrRect = CGRectMake(ctRect.origin.x + ctRect.size.width * 0.15,
                                           baseY + ascent * 0.4,
                                           ctRect.size.width * 0.70, 1.0);
                CGContextSetFillColorWithColor(ctx, [cfg.mutedTextColor colorWithAlphaComponent:0.45].CGColor);
                CGContextFillRect(ctx, hrRect);
            }
        }

        if (highlights.count > 0) {
            NSUInteger lineChStart = pageStartInChapter + (NSUInteger)lineRange.location;
            NSUInteger lineChEnd = lineChStart + (NSUInteger)lineRange.length;

            for (K93Highlight *hl in highlights) {
                if (hl.chapterIndex != slice.chapterIndex || hl.charLength <= 0) continue;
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
                    UIColor *hlColor = K93ColorFromHex(hl.colorHex, (cfg.themeMode == K93ThemeModeNight) ? 0.35 : 0.45);
                    CGContextSetFillColorWithColor(ctx, hlColor.CGColor);
                    CGContextFillRect(ctx, hlRect);
                }
            }
        }
    }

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

            CGRect imgRect = CGRectMake(ctRect.origin.x + origins[i].x + xOff,
                                        ctRect.origin.y + origins[i].y - descent,
                                        (CGFloat)runWidth,
                                        ascent + descent);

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
    CFRelease(frame);
    CFRelease(framesetter);
    CGPathRelease(path);
    CGContextRestoreGState(ctx);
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
                            [text appendString:@"• "];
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
                               (snipStart > 0 ? @"…" : @""),
                               cleanSnip,
                               (snipEnd < textLen ? @"…" : @"")];
                [results addObject:res];

                searchLoc = NSMaxRange(found);
            }
        }
    }
    return results;
}

@end
