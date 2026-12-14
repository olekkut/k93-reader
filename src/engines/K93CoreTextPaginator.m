#import "K93CoreTextPaginator.h"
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
    /* Map family display names to reliable iOS 8 font names */
    NSString *baseName = fam;
    if ([fam isEqualToString:@"Palatino"])            baseName = @"Palatino-Roman";
    else if ([fam isEqualToString:@"Avenir"])         baseName = @"Avenir-Book";
    else if ([fam isEqualToString:@"Helvetica Neue"]) baseName = @"HelveticaNeue";
    else if ([fam isEqualToString:@"Charter"])        baseName = @"Georgia"; /* iOS 8 fallback if Charter unavailable */
    else if ([fam isEqualToString:@"Courier"])        baseName = @"Courier";

    /* Check if Charter exists natively via UIFont */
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

@interface K93CoreTextPaginator ()
@property (nonatomic, readwrite, strong) K93TextDocument *document;
@property (nonatomic, readwrite, strong) K93TextLayoutConfig *layoutConfig;
@property (nonatomic, readwrite) NSInteger totalPageCount;
@property (nonatomic, readwrite) NSInteger totalCharacterCount;
@property (nonatomic, strong) NSMutableArray<NSAttributedString *> *chapterAttrStrings;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *chapterCharStarts;
@property (nonatomic, strong) NSMutableArray<K93PageSlice *> *pageSlices;
@property (nonatomic, strong) NSMutableArray<K93ImageAttachmentInfo *> *imageAttachments;
@property (nonatomic, strong) NSCache *inlineImageCache;
@end

@implementation K93CoreTextPaginator

- (instancetype)initWithDocument:(K93TextDocument *)document {
    self = [super init];
    if (!self) return nil;

    _document = document;
    _chapterAttrStrings = [NSMutableArray array];
    _chapterCharStarts = [NSMutableArray array];
    _pageSlices = [NSMutableArray array];
    _imageAttachments = [NSMutableArray array];

    _inlineImageCache = [[NSCache alloc] init];
    _inlineImageCache.countLimit = 6;
    _inlineImageCache.totalCostLimit = 8 * 1024 * 1024; /* Strict 8 MB inline image cap */

    return self;
}

- (void)clearCaches {
    [self.inlineImageCache removeAllObjects];
}

- (CGRect)contentRectForBounds:(CGRect)bounds config:(K93TextLayoutConfig *)cfg {
    CGFloat w = fmax(120.0, bounds.size.width - cfg.marginHorizontal * 2.0);
    CGFloat h = fmax(120.0, bounds.size.height - cfg.marginVertical * 2.0);
    CGFloat x = (bounds.size.width - w) * 0.5;
    CGFloat y = (bounds.size.height - h) * 0.5;
    return CGRectMake(x, y, w, h);
}

- (CGSize)measureImageSizeForHref:(NSString *)href maxWidth:(CGFloat)maxW maxHeight:(CGFloat)maxH {
    NSData *data = [self.document resourceDataForHref:href];
    CGSize natural = CGSizeMake(fmin(maxW, 320.0), fmin(maxH, 200.0));
    if (data.length > 0) {
        CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        if (src != NULL) {
            NSDictionary *props = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
            CFRelease(src);
            CGFloat pw = [props[(id)kCGImagePropertyPixelWidth] doubleValue];
            CGFloat ph = [props[(id)kCGImagePropertyPixelHeight] doubleValue];
            if (pw > 1.0 && ph > 1.0) {
                natural = CGSizeMake(pw, ph);
            }
        }
    }

    CGFloat scale = 1.0;
    if (natural.width > maxW) scale = fmin(scale, maxW / natural.width);
    if (natural.height > maxH) scale = fmin(scale, maxH / natural.height);
    CGFloat dw = fmax(48.0, floor(natural.width * scale));
    CGFloat dh = fmax(32.0, floor(natural.height * scale));
    return CGSizeMake(dw, dh);
}

- (NSAttributedString *)buildAttributedStringForChapter:(K93TextChapter *)chapter
                                                 config:(K93TextLayoutConfig *)cfg
                                            contentSize:(CGSize)contentSize {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];

    CTFontRef bodyFont       = K93CreateFont(cfg.fontFamily, cfg.fontSize, NO, NO);
    CTFontRef boldFont       = K93CreateFont(cfg.fontFamily, cfg.fontSize, YES, NO);
    CTFontRef italicFont     = K93CreateFont(cfg.fontFamily, cfg.fontSize, NO, YES);
    CTFontRef boldItalicFont = K93CreateFont(cfg.fontFamily, cfg.fontSize, YES, YES);
    CTFontRef codeFont       = K93CreateFont(@"Courier", fmax(11.0, cfg.fontSize * 0.86), NO, NO);

    CTTextAlignment bodyAlign = (cfg.alignment == K93TextAlignmentJustified)
        ? kCTTextAlignmentJustified
        : kCTTextAlignmentLeft;

    CTParagraphStyleRef bodyPara  = K93CreateParagraphStyle(bodyAlign, cfg.lineHeight, cfg.fontSize * 0.55, 0.0, 0.0, 0.0, 0.0);
    CTParagraphStyleRef quotePara = K93CreateParagraphStyle(kCTTextAlignmentLeft, cfg.lineHeight, cfg.fontSize * 0.65, cfg.fontSize * 0.25, 22.0, 22.0, -12.0);
    CTParagraphStyleRef listPara  = K93CreateParagraphStyle(kCTTextAlignmentLeft, cfg.lineHeight, cfg.fontSize * 0.35, 0.0, 12.0, 26.0, 0.0);
    CTParagraphStyleRef codePara  = K93CreateParagraphStyle(kCTTextAlignmentLeft, 1.25, cfg.fontSize * 0.65, cfg.fontSize * 0.3, 12.0, 12.0, -12.0);
    CTParagraphStyleRef centerPara = K93CreateParagraphStyle(kCTTextAlignmentCenter, 1.15, cfg.fontSize * 0.7, cfg.fontSize * 0.4, 0.0, 0.0, 0.0);

    for (K93TextBlock *block in chapter.blocks) {
        if (block.type == K93TextBlockImage && block.imageHref.length > 0) {
            CGSize imgSize = [self measureImageSizeForHref:block.imageHref
                                                  maxWidth:contentSize.width
                                                 maxHeight:fmin(contentSize.height * 0.55, 340.0)];

            K93ImageAttachmentInfo *info = [[K93ImageAttachmentInfo alloc] init];
            info.href = block.imageHref;
            info.altText = block.imageAlt ?: @"";
            info.width = imgSize.width;
            info.height = imgSize.height;
            [self.imageAttachments addObject:info];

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

        /* Apply inline spans (offset by prefix.length) */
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

- (void)paginateWithConfig:(K93TextLayoutConfig *)config {
    self.layoutConfig = [config copy];
    [self.chapterAttrStrings removeAllObjects];
    [self.chapterCharStarts removeAllObjects];
    [self.pageSlices removeAllObjects];
    [self.imageAttachments removeAllObjects];

    CGSize vp = config.viewportSize;
    if (vp.width < 120.0) vp.width = 768.0;
    if (vp.height < 120.0) vp.height = 1024.0;

    CGRect bounds = CGRectMake(0, 0, vp.width, vp.height);
    CGRect contentRect = [self contentRectForBounds:bounds config:config];
    CGPathRef framePath = CGPathCreateWithRect(CGRectMake(0, 0, contentRect.size.width, contentRect.size.height), NULL);

    NSInteger globalCharPos = 0;
    NSInteger globalPageIdx = 0;

    for (NSUInteger chIdx = 0; chIdx < self.document.chapters.count; chIdx++) {
        @autoreleasepool {
            K93TextChapter *chapter = self.document.chapters[chIdx];
            NSAttributedString *attr = [self buildAttributedStringForChapter:chapter
                                                                      config:config
                                                                 contentSize:contentRect.size];
            [self.chapterAttrStrings addObject:attr];
            [self.chapterCharStarts addObject:@(globalCharPos)];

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
                slice.globalPageIndex = globalPageIdx++;
                slice.chapterIndex = (NSInteger)chIdx;
                slice.pageIndexInChapter = pageInCh++;
                slice.attributedRange = NSMakeRange((NSUInteger)loc, (NSUInteger)step);
                slice.globalCharOffset = globalCharPos + (NSInteger)loc;
                slice.globalCharLength = (NSInteger)step;
                slice.chapterTitle = chapter.title ?: @"";
                [self.pageSlices addObject:slice];

                loc += step;
            }

            if (framesetter != NULL) {
                CFRelease(framesetter);
            }
            globalCharPos += (NSInteger)textLen;
        }
    }

    CGPathRelease(framePath);

    self.totalPageCount = (NSInteger)self.pageSlices.count;
    self.totalCharacterCount = globalCharPos;
}

#pragma mark - Mapping & Accessors

- (K93PageSlice *)pageSliceAtIndex:(NSInteger)globalPageIndex {
    if (globalPageIndex < 0 || (NSUInteger)globalPageIndex >= self.pageSlices.count) {
        return nil;
    }
    return self.pageSlices[(NSUInteger)globalPageIndex];
}

- (NSInteger)globalPageIndexForChapter:(NSInteger)chapterIndex charOffsetInChapter:(NSInteger)offset {
    if (self.pageSlices.count == 0) return 0;
    NSInteger clampedCh = MAX(0, MIN(chapterIndex, (NSInteger)self.chapterCharStarts.count - 1));
    NSInteger chStart = self.chapterCharStarts[(NSUInteger)clampedCh].integerValue;
    return [self globalPageIndexForGlobalCharOffset:(chStart + MAX(0, offset))];
}

- (NSInteger)globalPageIndexForGlobalCharOffset:(NSInteger)globalCharOffset {
    if (self.pageSlices.count == 0) return 0;
    if (globalCharOffset <= 0) return 0;

    NSInteger lo = 0;
    NSInteger hi = (NSInteger)self.pageSlices.count - 1;
    NSInteger best = 0;

    while (lo <= hi) {
        NSInteger mid = lo + (hi - lo) / 2;
        K93PageSlice *s = self.pageSlices[(NSUInteger)mid];
        if (s.globalCharOffset <= globalCharOffset) {
            best = mid;
            if (globalCharOffset < s.globalCharOffset + s.globalCharLength) {
                return mid;
            }
            lo = mid + 1;
        } else {
            hi = mid - 1;
        }
    }
    return best;
}

- (NSInteger)globalCharOffsetForPageIndex:(NSInteger)globalPageIndex {
    K93PageSlice *s = [self pageSliceAtIndex:globalPageIndex];
    return s ? s.globalCharOffset : 0;
}

- (NSAttributedString *)attributedStringForChapter:(NSInteger)chapterIndex {
    if (chapterIndex < 0 || (NSUInteger)chapterIndex >= self.chapterAttrStrings.count) {
        return nil;
    }
    return self.chapterAttrStrings[(NSUInteger)chapterIndex];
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

    NSData *data = [self.document resourceDataForHref:info.href];
    if (data.length == 0) return nil;

    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (src == NULL) return nil;

    CGFloat maxPx = ceil(fmax(info.width, info.height) * 2.0);
    if (maxPx < 64.0) maxPx = 512.0;
    if (maxPx > 1200.0) maxPx = 1200.0;

    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @((NSInteger)maxPx)
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (cgImg == NULL) return nil;

    UIImage *img = [UIImage imageWithCGImage:cgImg];
    CGImageRelease(cgImg);

    NSUInteger cost = (NSUInteger)(img.size.width * img.size.height * 4.0);
    [self.inlineImageCache setObject:img forKey:info.href cost:cost];
    return img;
}

#pragma mark - Direct CoreText Page Rendering

- (void)drawPageAtIndex:(NSInteger)globalPageIndex
              inContext:(CGContextRef)ctx
                 bounds:(CGRect)bounds
             highlights:(NSArray<K93Highlight *> *)highlights {
    if (ctx == NULL || self.layoutConfig == nil) return;

    K93TextLayoutConfig *cfg = self.layoutConfig;

    /* Fill page background */
    CGContextSaveGState(ctx);
    CGContextSetFillColorWithColor(ctx, cfg.backgroundColor.CGColor);
    CGContextFillRect(ctx, bounds);

    K93PageSlice *slice = [self pageSliceAtIndex:globalPageIndex];
    if (slice == nil) {
        CGContextRestoreGState(ctx);
        return;
    }

    NSAttributedString *chapterAttr = [self attributedStringForChapter:slice.chapterIndex];
    if (chapterAttr == nil || slice.attributedRange.location >= chapterAttr.length) {
        CGContextRestoreGState(ctx);
        return;
    }

    NSUInteger clampedLen = MIN(slice.attributedRange.length, chapterAttr.length - slice.attributedRange.location);
    NSAttributedString *pageAttr = [chapterAttr attributedSubstringFromRange:NSMakeRange(slice.attributedRange.location, clampedLen)];

    CGRect contentRect = [self contentRectForBounds:bounds config:cfg];

    /* Flip UIKit top-left coordinates to CoreText bottom-left coordinates */
    CGContextTranslateCTM(ctx, 0.0, bounds.size.height);
    CGContextScaleCTM(ctx, 1.0, -1.0);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);

    /* CoreText frame rect in flipped coordinates */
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

    /* Pass 1: Draw block backgrounds (code blocks, blockquote bars, horizontal rules) and highlights */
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

        /* Draw highlight overlays intersecting this line */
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

    /* Pass 2: Draw CoreText glyphs */
    CTFrameDraw(frame, ctx);

    /* Pass 3: Draw inline image attachments inside their CTRun bounds */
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
                /* Clean placeholder box if image missing */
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
    CGSize vp = self.layoutConfig.viewportSize;
    if (vp.width < 10.0 || vp.height < 10.0) return nil;

    CGFloat effScale = (scale > 0.1) ? scale : 1.0;
    UIGraphicsBeginImageContextWithOptions(vp, YES, effScale);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    [self drawPageAtIndex:globalPageIndex inContext:ctx bounds:CGRectMake(0, 0, vp.width, vp.height) highlights:highlights];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

#pragma mark - Full-Text Search

- (NSArray<K93SearchResult *> *)searchText:(NSString *)query maxResults:(NSInteger)maxResults {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return @[];

    NSInteger cap = (maxResults > 0) ? maxResults : 100;
    NSMutableArray<K93SearchResult *> *results = [NSMutableArray array];

    for (NSUInteger chIdx = 0; chIdx < self.chapterAttrStrings.count && (NSInteger)results.count < cap; chIdx++) {
        NSString *text = self.chapterAttrStrings[chIdx].string;
        NSString *chTitle = (chIdx < self.document.chapters.count) ? self.document.chapters[chIdx].title : @"";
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
            res.chapterTitle = chTitle ?: @"";
            res.snippet = [NSString stringWithFormat:@"%@%@%@",
                           (snipStart > 0 ? @"…" : @""),
                           cleanSnip,
                           (snipEnd < textLen ? @"…" : @"")];
            [results addObject:res];

            searchLoc = NSMaxRange(found);
        }
    }
    return results;
}

@end
