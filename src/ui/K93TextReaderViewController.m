#import "K93TextReaderViewController.h"
#import "K93CoreTextPaginator.h"
#import "K93FontManager.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93SQLiteSchema.h"
#import "K93MemoryCoordinator.h"
#import "K93Theme.h"
#import "K93ReaderChrome.h"
#import "K93SettingsPanel.h"
#import "K93TOCBookmarksViewController.h"
#import "K93KoSyncClient.h"
#import "K93ModuleRegistry.h"
#import "K93DictionaryViewController.h"
#import "K93AudioPlayerViewController.h"
#import "K93ReadingStatsTracker.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <stdlib.h>
#import <string.h>

static NSString * const kK93TextShowProgressBarKey   = @"K93PrefShowProgressBar";
static NSString * const kK93TextFooterDisplayModeKey = @"K93PrefFooterDisplayMode";
static NSString * const kK93GlobalFontFamilyKey      = @"K93GlobalTextFontFamily";
static NSString * const kK93GlobalFontSizeKey        = @"K93GlobalTextFontSize";
static NSString * const kK93GlobalLineHeightKey      = @"K93GlobalTextLineHeight";
static NSString * const kK93GlobalMarginHKey         = @"K93GlobalTextMarginH";
static NSString * const kK93GlobalMarginVKey         = @"K93GlobalTextMarginV";
static NSString * const kK93GlobalAlignmentKey        = @"K93GlobalTextAlignment";
static NSString * const kK93GlobalColumnModeKey       = @"K93GlobalTextColumnMode";
static NSString * const kK93GlobalShowFooterKey       = @"K93GlobalTextShowFooter";
static NSString * const kK93GlobalHyphenationKey      = @"K93GlobalTextHyphenation";
static NSString * const kK93GlobalOverrideStylesKey   = @"K93GlobalTextOverrideStyles";
static NSString * const kK93GlobalParagraphSpacingKey = @"K93GlobalTextParagraphSpacing";
static NSString * const kK93GlobalFirstLineIndentKey  = @"K93GlobalTextFirstLineIndent";

#pragma mark - Theme Highlight Slot, Tokenizer & Margin Note Glyph Helpers

static NSInteger k93_highlightColorSlotForHex(NSString * _Nullable colorHex) {
    if (colorHex.length == 0) return 0;
    NSArray<K93Theme *> *themes = [K93Theme allThemes];
    for (K93Theme *t in themes) {
        NSArray<NSString *> *hexes = t.highlightColorHexes;
        for (NSUInteger i = 0; i < hexes.count; i++) {
            if ([hexes[i] caseInsensitiveCompare:colorHex] == NSOrderedSame) {
                return (NSInteger)i;
            }
        }
    }
    return 0;
}

static UIImage *k93_iconMarginNoteGlyph(void) {
    static UIImage *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGSize sz = CGSizeMake(16.0, 16.0);
        UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
        CGContextRef ctx = UIGraphicsGetCurrentContext();
        CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
        CGContextSetLineWidth(ctx, 1.2);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextSetLineJoin(ctx, kCGLineJoinRound);

        /* Quiet 16x16pt lined note box with folded top-right corner */
        CGContextMoveToPoint(ctx, 2.5, 1.5);
        CGContextAddLineToPoint(ctx, 10.5, 1.5);
        CGContextAddLineToPoint(ctx, 13.5, 4.5);
        CGContextAddLineToPoint(ctx, 13.5, 14.5);
        CGContextAddLineToPoint(ctx, 2.5, 14.5);
        CGContextClosePath(ctx);
        CGContextStrokePath(ctx);

        CGContextMoveToPoint(ctx, 10.5, 1.5);
        CGContextAddLineToPoint(ctx, 10.5, 4.5);
        CGContextAddLineToPoint(ctx, 13.5, 4.5);
        CGContextStrokePath(ctx);

        /* Three crisp horizontal lines inside note glyph */
        CGContextSetLineWidth(ctx, 1.0);
        CGContextMoveToPoint(ctx, 4.8, 7.0);
        CGContextAddLineToPoint(ctx, 11.2, 7.0);
        CGContextMoveToPoint(ctx, 4.8, 9.6);
        CGContextAddLineToPoint(ctx, 11.2, 9.6);
        CGContextMoveToPoint(ctx, 4.8, 12.2);
        CGContextAddLineToPoint(ctx, 9.4, 12.2);
        CGContextStrokePath(ctx);

        UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        cached = [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    });
    return cached;
}

static NSRange k93_tokenizeRangeInString(NSString *text, NSUInteger charIndex, CFOptionFlags unit) {
    if (text.length == 0 || charIndex >= text.length) {
        return NSMakeRange(NSNotFound, 0);
    }

    NSUInteger winHalf = (unit == kCFStringTokenizerUnitSentence) ? 2048U : 256U;
    NSUInteger winStart = (charIndex > winHalf) ? (charIndex - winHalf) : 0U;
    NSUInteger winEnd = MIN(text.length, charIndex + winHalf);
    if (winEnd <= winStart) {
        return NSMakeRange(NSNotFound, 0);
    }

    CFRange searchRange = CFRangeMake((CFIndex)winStart, (CFIndex)(winEnd - winStart));
    CFStringTokenizerRef tok = CFStringTokenizerCreate(kCFAllocatorDefault,
                                                       (__bridge CFStringRef)text,
                                                       searchRange,
                                                       unit,
                                                       NULL);
    if (tok == NULL) {
        return NSMakeRange(NSNotFound, 0);
    }

    CFRange found = CFRangeMake(kCFNotFound, 0);
    NSUInteger probeOffsets[3] = {
        charIndex,
        (charIndex > winStart) ? (charIndex - 1U) : charIndex,
        (charIndex + 1U < winEnd) ? (charIndex + 1U) : charIndex
    };
    for (int p = 0; p < 3; p++) {
        CFStringTokenizerTokenType ttype = CFStringTokenizerGoToTokenAtIndex(tok, (CFIndex)probeOffsets[p]);
        if (ttype != kCFStringTokenizerTokenNone) {
            CFRange r = CFStringTokenizerGetCurrentTokenRange(tok);
            if (r.location != kCFNotFound && r.length > 0) {
                if (unit == kCFStringTokenizerUnitWord) {
                    NSString *tokStr = [text substringWithRange:NSMakeRange((NSUInteger)r.location, (NSUInteger)r.length)];
                    if ([tokStr rangeOfCharacterFromSet:[NSCharacterSet alphanumericCharacterSet]].location != NSNotFound) {
                        found = r;
                        break;
                    }
                    if (found.location == kCFNotFound) {
                        found = r;
                    }
                } else {
                    found = r;
                    break;
                }
            }
        }
    }
    CFRelease(tok);

    if (found.location == kCFNotFound || found.length <= 0) {
        return NSMakeRange(NSNotFound, 0);
    }

    NSRange res = NSMakeRange((NSUInteger)found.location, (NSUInteger)found.length);
    NSCharacterSet *trimSet = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    while (res.length > 0 && [trimSet characterIsMember:[text characterAtIndex:res.location]]) {
        res.location++;
        res.length--;
    }
    while (res.length > 0 && [trimSet characterIsMember:[text characterAtIndex:NSMaxRange(res) - 1U]]) {
        res.length--;
    }
    return (res.length > 0) ? res : NSMakeRange(NSNotFound, 0);
}

static NSString * _Nullable k93_firstCleanWordFromString(NSString *text) {
    if (text.length == 0) return nil;
    NSRange wr = k93_tokenizeRangeInString(text, 0, kCFStringTokenizerUnitWord);
    if (wr.location != NSNotFound && wr.length > 0 && NSMaxRange(wr) <= text.length) {
        NSString *w = [text substringWithRange:wr];
        w = [w stringByTrimmingCharactersInSet:[NSCharacterSet punctuationCharacterSet]];
        if (w.length > 0) return w;
    }
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    NSRange firstAlnum = [text rangeOfCharacterFromSet:alnum];
    if (firstAlnum.location == NSNotFound) return nil;
    NSRange wr2 = k93_tokenizeRangeInString(text, firstAlnum.location, kCFStringTokenizerUnitWord);
    if (wr2.location != NSNotFound && wr2.length > 0 && NSMaxRange(wr2) <= text.length) {
        return [text substringWithRange:wr2];
    }
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *k93_cleanSelectedText(NSString *raw) {
    if (raw.length == 0) return @"";
    NSString *s = [[[raw stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""]
                    stringByReplacingOccurrencesOfString:@"\u200B" withString:@""]
                   stringByReplacingOccurrencesOfString:@"\u00AD" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static void k93_appendRangeRectsFromCTFrame(CTFrameRef frame,
                                            CGRect ctRect,
                                            CGFloat boundsHeight,
                                            NSUInteger pageStartInChapter,
                                            NSUInteger rangeStart,
                                            NSUInteger rangeEnd,
                                            NSMutableArray<NSValue *> *outRects,
                                            BOOL *inOutFoundFirst,
                                            CGFloat *outFirstBaselineY) {
    if (frame == NULL || rangeStart >= rangeEnd) return;
    CFArrayRef lines = CTFrameGetLines(frame);
    CFIndex lineCount = CFArrayGetCount(lines);
    if (lineCount <= 0) return;

    CGPoint *origins = (CGPoint *)malloc((size_t)lineCount * sizeof(CGPoint));
    if (origins == NULL) return;
    CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), origins);

    for (CFIndex i = 0; i < lineCount; i++) {
        CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, i);
        CFRange lineRange = CTLineGetStringRange(line);
        if (lineRange.location < 0 || lineRange.length <= 0) continue;

        NSUInteger lineChStart = pageStartInChapter + (NSUInteger)lineRange.location;
        NSUInteger lineChEnd = lineChStart + (NSUInteger)lineRange.length;
        NSUInteger ovStart = MAX(lineChStart, rangeStart);
        NSUInteger ovEnd = MIN(lineChEnd, rangeEnd);
        if (ovStart >= ovEnd) continue;

        CGFloat ascent = 0.0, descent = 0.0, leading = 0.0;
        CTLineGetTypographicBounds(line, &ascent, &descent, &leading);

        CFIndex relStart = (CFIndex)(ovStart - pageStartInChapter);
        CFIndex relEnd = (CFIndex)(ovEnd - pageStartInChapter);
        CGFloat x0 = CTLineGetOffsetForStringIndex(line, relStart, NULL);
        CGFloat x1 = CTLineGetOffsetForStringIndex(line, relEnd, NULL);
        CGFloat minX = MIN(x0, x1);
        CGFloat spanW = MAX(2.0, fabs(x1 - x0));

        CGFloat ctBaseX = ctRect.origin.x + origins[i].x;
        CGFloat ctBaseY = ctRect.origin.y + origins[i].y;
        CGFloat uiTopY = boundsHeight - (ctBaseY + ascent);
        CGFloat uiH = ascent + descent;

        CGRect uiRect = CGRectMake(floor(ctBaseX + minX),
                                   floor(uiTopY - 1.0),
                                   ceil(spanW),
                                   ceil(uiH + 2.0));
        [outRects addObject:[NSValue valueWithCGRect:uiRect]];

        if (inOutFoundFirst && !(*inOutFoundFirst)) {
            *inOutFoundFirst = YES;
            if (outFirstBaselineY) {
                *outFirstBaselineY = boundsHeight - ctBaseY;
            }
        }
    }

    free(origins);
}

#pragma mark - Native CoreText Page Canvas + CAShapeLayer Highlight & Margin Note Overlay

@interface K93TextPageView : UIView {
    CTFrameRef _cachedLeftFrame;
    CTFrameRef _cachedRightFrame;
}
@property (nonatomic, strong, nullable) K93CoreTextPaginator *paginator;
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, copy) NSArray<K93Highlight *> *highlights;
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, strong) UIColor *pageBackgroundColor;

@property (nonatomic, assign) NSInteger selectionChapterIndex;
@property (nonatomic, assign) NSRange selectionRange;
@property (nonatomic, assign) NSInteger selectionColorSlot; /* -1 = accent tint, 0..3 = theme highlight slot */

@property (nonatomic, copy, nullable) void (^onTapMarginNote)(K93Highlight *highlight);

@property (nonatomic, assign) CGRect cachedLeftRect;
@property (nonatomic, assign) CGRect cachedRightRect;
@property (nonatomic, assign) CGRect cachedLeftCTRect;
@property (nonatomic, assign) CGRect cachedRightCTRect;
@property (nonatomic, assign) NSInteger cachedColumnCount;
@property (nonatomic, assign) NSInteger cachedPageIndex;
@property (nonatomic, assign) NSInteger cachedChapterIndex;
@property (nonatomic, assign) NSRange cachedSliceRange;
@property (nonatomic, strong, nullable) NSAttributedString *cachedPageAttr;
@property (nonatomic, assign) CGSize cachedBoundsSize;

@property (nonatomic, strong) NSArray<CAShapeLayer *> *highlightLayers;
@property (nonatomic, strong) CAShapeLayer *selectionLayer;
@property (nonatomic, strong) NSMutableArray<UIButton *> *marginNoteButtons;
@property (nonatomic, strong) NSMutableArray<K93Highlight *> *marginNoteHighlights;

- (void)invalidateFrameCache;
- (void)updateOverlayLayers;
- (NSUInteger)hitTestChapterCharIndexAtPoint:(CGPoint)point outChapterIndex:(NSInteger * _Nullable)outChapterIndex;
- (nullable K93Highlight *)savedHighlightAtPoint:(CGPoint)point;
- (CGRect)boundingRectForChapterRange:(NSRange)chapterRange inChapterIndex:(NSInteger)chapterIndex;
@end

@implementation K93TextPageView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        self.contentMode = UIViewContentModeRedraw;
        _theme = [K93Theme themeForMode:K93ThemeModeDay];
        _pageBackgroundColor = [UIColor whiteColor];
        _highlights = @[];
        _selectionChapterIndex = -1;
        _selectionRange = NSMakeRange(NSNotFound, 0);
        _selectionColorSlot = -1;
        _cachedPageIndex = -1;
        _cachedChapterIndex = -1;
        _cachedSliceRange = NSMakeRange(0, 0);
        _marginNoteButtons = [NSMutableArray array];
        _marginNoteHighlights = [NSMutableArray array];

        NSDictionary *noAnim = @{
            @"path": [NSNull null],
            @"fillColor": [NSNull null],
            @"hidden": [NSNull null]
        };

        NSMutableArray<CAShapeLayer *> *hlLayers = [NSMutableArray arrayWithCapacity:4];
        for (int i = 0; i < 4; i++) {
            CAShapeLayer *layer = [CAShapeLayer layer];
            layer.actions = noAnim;
            [self.layer addSublayer:layer];
            [hlLayers addObject:layer];
        }
        _highlightLayers = [hlLayers copy];

        _selectionLayer = [CAShapeLayer layer];
        _selectionLayer.actions = noAnim;
        [self.layer addSublayer:_selectionLayer];
    }
    return self;
}

- (void)dealloc {
    [self invalidateFrameCache];
}

- (void)invalidateFrameCache {
    if (_cachedLeftFrame != NULL) {
        CFRelease(_cachedLeftFrame);
        _cachedLeftFrame = NULL;
    }
    if (_cachedRightFrame != NULL) {
        CFRelease(_cachedRightFrame);
        _cachedRightFrame = NULL;
    }
    self.cachedPageIndex = -1;
    self.cachedChapterIndex = -1;
    self.cachedSliceRange = NSMakeRange(0, 0);
    self.cachedPageAttr = nil;
    self.cachedBoundsSize = CGSizeZero;
    self.cachedLeftRect = CGRectZero;
    self.cachedRightRect = CGRectZero;
    self.cachedLeftCTRect = CGRectZero;
    self.cachedRightCTRect = CGRectZero;
    self.cachedColumnCount = 1;
}

- (void)setFrame:(CGRect)frame {
    CGSize prevSize = self.bounds.size;
    [super setFrame:frame];
    if (!CGSizeEqualToSize(prevSize, self.bounds.size)) {
        [self invalidateFrameCache];
    }
}

- (BOOL)ensurePageFramesReady {
    if (!self.paginator || self.paginator.totalPageCount <= 0) {
        return NO;
    }
    CGRect bounds = self.bounds;
    if (bounds.size.width < 40.0 || bounds.size.height < 40.0) {
        return NO;
    }

    if (_cachedLeftFrame != NULL &&
        self.cachedPageIndex == self.pageIndex &&
        CGSizeEqualToSize(self.cachedBoundsSize, bounds.size)) {
        return YES;
    }

    [self invalidateFrameCache];

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.pageIndex];
    if (!slice) return NO;

    NSAttributedString *chapterAttr = [self.paginator attributedStringForChapter:slice.chapterIndex];
    if (!chapterAttr || slice.attributedRange.location >= chapterAttr.length) {
        return NO;
    }

    NSUInteger clampedLen = MIN(slice.attributedRange.length, chapterAttr.length - slice.attributedRange.location);
    if (clampedLen == 0) return NO;
    NSAttributedString *pageAttr = [chapterAttr attributedSubstringFromRange:NSMakeRange(slice.attributedRange.location, clampedLen)];

    CGRect leftRect = CGRectZero;
    CGRect rightRect = CGRectZero;
    NSInteger colCount = 1;
    [self.paginator columnRectsForBounds:bounds outLeftRect:&leftRect outRightRect:&rightRect outColumnCount:&colCount];

    CGFloat h = bounds.size.height;
    CGRect leftCTRect = CGRectMake(leftRect.origin.x,
                                   h - CGRectGetMaxY(leftRect),
                                   leftRect.size.width,
                                   leftRect.size.height);
    CGRect rightCTRect = CGRectZero;

    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)pageAttr);
    if (framesetter == NULL) return NO;

    CGPathRef leftPath = CGPathCreateWithRect(leftCTRect, NULL);
    CTFrameRef leftFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), leftPath, NULL);
    CGPathRelease(leftPath);

    CTFrameRef rightFrame = NULL;
    if (colCount == 2 && !CGRectIsEmpty(rightRect) && leftFrame != NULL) {
        CFRange leftVis = CTFrameGetVisibleStringRange(leftFrame);
        CFIndex rightStart = leftVis.length;
        if (rightStart > 0 && rightStart < (CFIndex)pageAttr.length) {
            rightCTRect = CGRectMake(rightRect.origin.x,
                                     h - CGRectGetMaxY(rightRect),
                                     rightRect.size.width,
                                     rightRect.size.height);
            CGPathRef rightPath = CGPathCreateWithRect(rightCTRect, NULL);
            rightFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(rightStart, 0), rightPath, NULL);
            CGPathRelease(rightPath);
        }
    }
    CFRelease(framesetter);

    if (leftFrame == NULL) {
        if (rightFrame != NULL) CFRelease(rightFrame);
        return NO;
    }

    _cachedLeftFrame = leftFrame;
    _cachedRightFrame = rightFrame;
    self.cachedLeftRect = leftRect;
    self.cachedRightRect = rightRect;
    self.cachedLeftCTRect = leftCTRect;
    self.cachedRightCTRect = rightCTRect;
    self.cachedColumnCount = colCount;
    self.cachedPageIndex = self.pageIndex;
    self.cachedChapterIndex = slice.chapterIndex;
    self.cachedSliceRange = NSMakeRange(slice.attributedRange.location, clampedLen);
    self.cachedPageAttr = pageAttr;
    self.cachedBoundsSize = bounds.size;
    return YES;
}

- (NSArray<NSValue *> *)rectsForChapterRange:(NSRange)chapterRange
                              inChapterIndex:(NSInteger)chapterIndex
                           outFirstBaselineY:(CGFloat * _Nullable)outFirstBaselineY
                      outStartsInRightColumn:(BOOL * _Nullable)outStartsInRightColumn {
    if (outStartsInRightColumn) *outStartsInRightColumn = NO;
    if (chapterRange.location == NSNotFound || chapterRange.length == 0) return @[];
    if (![self ensurePageFramesReady]) return @[];
    if (chapterIndex != self.cachedChapterIndex) return @[];

    NSUInteger sliceStart = self.cachedSliceRange.location;
    NSUInteger sliceEnd = NSMaxRange(self.cachedSliceRange);
    NSUInteger ovStart = MAX(chapterRange.location, sliceStart);
    NSUInteger ovEnd = MIN(NSMaxRange(chapterRange), sliceEnd);
    if (ovStart >= ovEnd) return @[];

    NSMutableArray<NSValue *> *rects = [NSMutableArray array];
    BOOL foundFirst = NO;
    CGFloat baselineY = 0.0;
    CGFloat h = self.bounds.size.height;

    k93_appendRangeRectsFromCTFrame(_cachedLeftFrame,
                                    self.cachedLeftCTRect,
                                    h,
                                    sliceStart,
                                    ovStart,
                                    ovEnd,
                                    rects,
                                    &foundFirst,
                                    &baselineY);

    BOOL foundBeforeRight = foundFirst;
    if (_cachedRightFrame != NULL) {
        k93_appendRangeRectsFromCTFrame(_cachedRightFrame,
                                        self.cachedRightCTRect,
                                        h,
                                        sliceStart,
                                        ovStart,
                                        ovEnd,
                                        rects,
                                        &foundFirst,
                                        &baselineY);
        if (!foundBeforeRight && foundFirst && outStartsInRightColumn) {
            *outStartsInRightColumn = YES;
        }
    }

    if (outFirstBaselineY) {
        *outFirstBaselineY = baselineY;
    }
    return rects;
}

- (CGRect)boundingRectForChapterRange:(NSRange)chapterRange inChapterIndex:(NSInteger)chapterIndex {
    NSArray<NSValue *> *rects = [self rectsForChapterRange:chapterRange
                                            inChapterIndex:chapterIndex
                                         outFirstBaselineY:NULL
                                    outStartsInRightColumn:NULL];
    CGRect u = CGRectNull;
    for (NSValue *v in rects) {
        CGRect r = [v CGRectValue];
        u = CGRectIsNull(u) ? r : CGRectUnion(u, r);
    }
    return CGRectIsNull(u) ? CGRectZero : u;
}

- (NSUInteger)hitTestChapterCharIndexAtPoint:(CGPoint)point outChapterIndex:(NSInteger * _Nullable)outChapterIndex {
    if (outChapterIndex) *outChapterIndex = -1;
    if (![self ensurePageFramesReady] || self.cachedPageAttr.length == 0) {
        return NSNotFound;
    }

    CGFloat h = self.bounds.size.height;
    CTFrameRef targetFrame = _cachedLeftFrame;
    CGRect targetCTRect = self.cachedLeftCTRect;
    if (self.cachedColumnCount == 2 &&
        _cachedRightFrame != NULL &&
        !CGRectIsEmpty(self.cachedRightRect) &&
        point.x >= CGRectGetMinX(self.cachedRightRect) - 24.0) {
        targetFrame = _cachedRightFrame;
        targetCTRect = self.cachedRightCTRect;
    }
    if (targetFrame == NULL) return NSNotFound;

    CFArrayRef lines = CTFrameGetLines(targetFrame);
    CFIndex lineCount = CFArrayGetCount(lines);
    if (lineCount <= 0) return NSNotFound;

    CGPoint *origins = (CGPoint *)malloc((size_t)lineCount * sizeof(CGPoint));
    if (origins == NULL) return NSNotFound;
    CTFrameGetLineOrigins(targetFrame, CFRangeMake(0, 0), origins);

    /* Convert UIKit touch point (ux, uy) -> CoreText coordinates (ux, h - uy) */
    CGFloat ctTapX = point.x;
    CGFloat ctTapY = h - point.y;
    CGFloat relX = ctTapX - targetCTRect.origin.x;
    CGFloat relY = ctTapY - targetCTRect.origin.y;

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

    NSUInteger resolvedChapterIdx = NSNotFound;
    if (bestLine >= 0) {
        CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, bestLine);
        CFRange lineRange = CTLineGetStringRange(line);
        CGPoint localPt = CGPointMake(relX - origins[bestLine].x, 0.0);
        CFIndex relChar = CTLineGetStringIndexForPosition(line, localPt);
        if (relChar != kCFNotFound && lineRange.length > 0) {
            CFIndex lineMax = lineRange.location + lineRange.length - 1;
            if (relChar > lineMax) relChar = lineMax;
            if (relChar < lineRange.location) relChar = lineRange.location;
            if (relChar >= 0 && (NSUInteger)relChar < self.cachedPageAttr.length) {
                resolvedChapterIdx = self.cachedSliceRange.location + (NSUInteger)relChar;
                if (outChapterIndex) {
                    *outChapterIndex = self.cachedChapterIndex;
                }
            }
        }
    }

    free(origins);
    return resolvedChapterIdx;
}

- (nullable K93Highlight *)savedHighlightAtPoint:(CGPoint)point {
    NSInteger hitCh = -1;
    NSUInteger hitOffset = [self hitTestChapterCharIndexAtPoint:point outChapterIndex:&hitCh];
    if (hitOffset == NSNotFound || hitCh < 0) return nil;

    for (K93Highlight *hl in self.highlights) {
        if (hl.chapterIndex != hitCh || hl.charLength <= 0) continue;
        NSUInteger start = (NSUInteger)MAX(0, hl.charOffset);
        NSUInteger end = start + (NSUInteger)hl.charLength;
        if (hitOffset >= start && hitOffset < end) {
            return hl;
        }
    }
    return nil;
}

- (void)clearMarginNoteButtons {
    for (UIButton *btn in self.marginNoteButtons) {
        [btn removeFromSuperview];
    }
    [self.marginNoteButtons removeAllObjects];
    [self.marginNoteHighlights removeAllObjects];
}

- (void)handleMarginNoteButtonTapped:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || (NSUInteger)idx >= self.marginNoteHighlights.count) return;
    K93Highlight *hl = self.marginNoteHighlights[(NSUInteger)idx];
    if (self.onTapMarginNote) {
        self.onTapMarginNote(hl);
    }
}

- (void)updateOverlayLayers {
    [self clearMarginNoteButtons];

    if (![self ensurePageFramesReady]) {
        for (CAShapeLayer *layer in self.highlightLayers) {
            layer.path = NULL;
        }
        self.selectionLayer.path = NULL;
        return;
    }

    K93Theme *theme = self.theme ?: [K93Theme themeForMode:K93ThemeModeDay];
    CGFloat hlAlpha = theme.isLightTheme ? 0.36 : 0.42;

    CGMutablePathRef slotPaths[4];
    for (int i = 0; i < 4; i++) {
        slotPaths[i] = CGPathCreateMutable();
    }

    NSMutableArray<NSNumber *> *usedLeftNoteYs = [NSMutableArray array];
    NSMutableArray<NSNumber *> *usedRightNoteYs = [NSMutableArray array];
    CGFloat viewW = self.bounds.size.width;
    CGFloat viewH = self.bounds.size.height;

    for (K93Highlight *hl in self.highlights) {
        if (hl.chapterIndex != self.cachedChapterIndex || hl.charLength <= 0) continue;
        NSRange hlRange = NSMakeRange((NSUInteger)MAX(0, hl.charOffset), (NSUInteger)hl.charLength);
        CGFloat firstBaselineY = 0.0;
        BOOL startsInRight = NO;
        NSArray<NSValue *> *rects = [self rectsForChapterRange:hlRange
                                                inChapterIndex:hl.chapterIndex
                                             outFirstBaselineY:&firstBaselineY
                                        outStartsInRightColumn:&startsInRight];
        if (rects.count == 0) continue;

        NSInteger slot = k93_highlightColorSlotForHex(hl.colorHex);
        if (slot < 0 || slot >= 4) slot = 0;
        for (NSValue *val in rects) {
            CGPathAddRect(slotPaths[slot], NULL, [val CGRectValue]);
        }

        /* Quiet 16x16pt lined note glyph inside right margin wrapped in a 44x44pt touch hit zone */
        if (hl.note.length > 0) {
            CGFloat glyphX;
            NSMutableArray<NSNumber *> *usedYs;
            if (self.cachedColumnCount == 2 && !CGRectIsEmpty(self.cachedRightRect)) {
                if (startsInRight) {
                    glyphX = MIN(viewW - 20.0, CGRectGetMaxX(self.cachedRightRect) + 8.0);
                    usedYs = usedRightNoteYs;
                } else {
                    CGFloat gutterW = CGRectGetMinX(self.cachedRightRect) - CGRectGetMaxX(self.cachedLeftRect);
                    glyphX = CGRectGetMaxX(self.cachedLeftRect) + floor(MAX(4.0, (gutterW - 16.0) * 0.5));
                    usedYs = usedLeftNoteYs;
                }
            } else {
                glyphX = MIN(viewW - 22.0, CGRectGetMaxX(self.cachedLeftRect) + 12.0);
                usedYs = usedRightNoteYs;
            }

            CGFloat centerY = firstBaselineY - 6.0;
            BOOL collided = YES;
            int guard = 0;
            while (collided && guard < 12) {
                collided = NO;
                for (NSNumber *yNum in usedYs) {
                    if (fabs(centerY - (CGFloat)[yNum doubleValue]) < 24.0) {
                        centerY += 24.0;
                        collided = YES;
                        break;
                    }
                }
                guard++;
            }
            centerY = MAX(24.0, MIN(viewH - 24.0, centerY));
            [usedYs addObject:@(centerY)];

            CGFloat btnX = floor(glyphX + 8.0 - 22.0);
            btnX = MAX(0.0, MIN(viewW - 44.0, btnX));
            CGFloat btnY = floor(centerY - 22.0);
            btnY = MAX(0.0, MIN(viewH - 44.0, btnY));

            UIButton *noteBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            noteBtn.frame = CGRectMake(btnX, btnY, 44.0, 44.0);
            [noteBtn setImage:k93_iconMarginNoteGlyph() forState:UIControlStateNormal];
            noteBtn.tintColor = theme.mutedColor;
            noteBtn.contentMode = UIViewContentModeCenter;
            noteBtn.accessibilityLabel = @"View or edit note";
            noteBtn.tag = (NSInteger)self.marginNoteHighlights.count;
            [noteBtn addTarget:self action:@selector(handleMarginNoteButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self addSubview:noteBtn];
            [self.marginNoteButtons addObject:noteBtn];
            [self.marginNoteHighlights addObject:hl];
        }
    }

    NSArray<UIColor *> *themeColors = theme.highlightColors;
    for (NSUInteger i = 0; i < 4; i++) {
        CAShapeLayer *layer = self.highlightLayers[i];
        UIColor *baseCol = (i < themeColors.count) ? themeColors[i] : theme.highlightColor;
        layer.fillColor = [baseCol colorWithAlphaComponent:hlAlpha].CGColor;
        layer.path = slotPaths[i];
        CGPathRelease(slotPaths[i]);
    }

    /* Active transient selection overlay */
    if (self.selectionChapterIndex == self.cachedChapterIndex &&
        self.selectionRange.location != NSNotFound &&
        self.selectionRange.length > 0) {
        NSArray<NSValue *> *selRects = [self rectsForChapterRange:self.selectionRange
                                                   inChapterIndex:self.selectionChapterIndex
                                                outFirstBaselineY:NULL
                                           outStartsInRightColumn:NULL];
        if (selRects.count > 0) {
            CGMutablePathRef selPath = CGPathCreateMutable();
            for (NSValue *val in selRects) {
                CGPathAddRect(selPath, NULL, [val CGRectValue]);
            }
            UIColor *selColor;
            if (self.selectionColorSlot >= 0 && (NSUInteger)self.selectionColorSlot < themeColors.count) {
                selColor = [themeColors[(NSUInteger)self.selectionColorSlot] colorWithAlphaComponent:(theme.isLightTheme ? 0.44 : 0.48)];
            } else {
                selColor = [theme.accentColor colorWithAlphaComponent:(theme.isLightTheme ? 0.22 : 0.34)];
            }
            self.selectionLayer.fillColor = selColor.CGColor;
            self.selectionLayer.path = selPath;
            CGPathRelease(selPath);
        } else {
            self.selectionLayer.path = NULL;
        }
    } else {
        self.selectionLayer.path = NULL;
    }
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    [self.pageBackgroundColor setFill];
    CGContextFillRect(ctx, rect);

    if (self.paginator && self.paginator.totalPageCount > 0) {
        /* Saved highlights & active selection render in flat CAShapeLayer overlays above */
        [self.paginator drawPageAtIndex:self.pageIndex
                              inContext:ctx
                                 bounds:self.bounds
                             highlights:@[]];
    }
}

@end

#pragma mark - Sleek Non-Blocking Loading Shimmer Card

@interface K93BookLoadingCardView : UIView
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) UILabel *formatBadgeLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIView *shimmerBar;
- (void)configureWithBook:(K93Book *)book;
- (void)applyTheme:(K93Theme *)theme;
- (void)setCoverImage:(nullable UIImage *)image;
- (void)showErrorMessage:(NSString *)message;
- (void)startShimmer;
- (void)stopShimmer;
@end

@implementation K93BookLoadingCardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;

        _cardView = [[UIView alloc] initWithFrame:CGRectZero];
        _cardView.layer.cornerRadius = 4.0;
        _cardView.layer.borderWidth = 1.0;
        [self addSubview:_cardView];

        _coverImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverImageView.contentMode = UIViewContentModeScaleAspectFill;
        _coverImageView.clipsToBounds = YES;
        _coverImageView.layer.cornerRadius = 5.0;
        _coverImageView.layer.borderWidth = 0.5;
        [_cardView addSubview:_coverImageView];

        _formatBadgeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatBadgeLabel.font = [UIFont boldSystemFontOfSize:11.0];
        _formatBadgeLabel.textAlignment = NSTextAlignmentCenter;
        [_coverImageView addSubview:_formatBadgeLabel];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_cardView addSubview:_titleLabel];

        _authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _authorLabel.font = [UIFont systemFontOfSize:12.5];
        _authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_cardView addSubview:_authorLabel];

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
        _spinner.hidesWhenStopped = YES;
        [_cardView addSubview:_spinner];

        _statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _statusLabel.font = [UIFont systemFontOfSize:12.0];
        _statusLabel.text = @"Opening book...";
        [_cardView addSubview:_statusLabel];

        _shimmerBar = [[UIView alloc] initWithFrame:CGRectZero];
        _shimmerBar.layer.cornerRadius = 2.0;
        [_cardView addSubview:_shimmerBar];
    }
    return self;
}

- (void)configureWithBook:(K93Book *)book {
    self.titleLabel.text = (book.title.length > 0) ? book.title : (book.fileName ?: @"Book");
    self.authorLabel.text = (book.author.length > 0) ? book.author : K93BookFormatBadgeTitle(book.format);
    self.formatBadgeLabel.text = K93BookFormatBadgeTitle(book.format);
    self.statusLabel.text = @"Opening book...";
}

- (void)setCoverImage:(nullable UIImage *)image {
    self.coverImageView.image = image;
    self.formatBadgeLabel.hidden = (image != nil);
}

- (void)showErrorMessage:(NSString *)message {
    [self stopShimmer];
    self.shimmerBar.hidden = YES;
    self.statusLabel.text = message ?: @"Unable to open book.";
    self.statusLabel.numberOfLines = 2;
}

- (void)applyTheme:(K93Theme *)theme {
    self.cardView.backgroundColor = theme.surfaceColor;
    self.cardView.layer.borderColor = theme.borderColor.CGColor;
    self.coverImageView.backgroundColor = theme.libraryChipBackgroundColor;
    self.coverImageView.layer.borderColor = theme.borderColor.CGColor;
    self.formatBadgeLabel.textColor = theme.secondaryTextColor;
    self.titleLabel.textColor = theme.textColor;
    self.authorLabel.textColor = theme.secondaryTextColor;
    self.statusLabel.textColor = theme.secondaryTextColor;
    self.spinner.activityIndicatorViewStyle = theme.isDark
        ? UIActivityIndicatorViewStyleWhite
        : UIActivityIndicatorViewStyleGray;
    self.shimmerBar.backgroundColor = [theme.accentColor colorWithAlphaComponent:0.45];
}

- (void)startShimmer {
    [self.spinner startAnimating];
    self.shimmerBar.hidden = NO;
    self.shimmerBar.alpha = 0.25;
    [UIView animateWithDuration:0.65
                          delay:0.0
                        options:(UIViewAnimationOptionRepeat | UIViewAnimationOptionAutoreverse | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        self.shimmerBar.alpha = 0.85;
    } completion:nil];
}

- (void)stopShimmer {
    [self.spinner stopAnimating];
    [self.shimmerBar.layer removeAllAnimations];
    self.shimmerBar.alpha = 0.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    CGFloat cardW = MIN(348.0, MAX(240.0, w - 48.0));
    CGFloat cardH = 120.0;
    self.cardView.frame = CGRectMake(floor((w - cardW) * 0.5), floor((h - cardH) * 0.48), cardW, cardH);

    CGFloat coverW = 58.0;
    CGFloat coverH = 88.0;
    self.coverImageView.frame = CGRectMake(16.0, 16.0, coverW, coverH);
    self.formatBadgeLabel.frame = self.coverImageView.bounds;

    CGFloat textX = CGRectGetMaxX(self.coverImageView.frame) + 14.0;
    CGFloat textW = MAX(100.0, cardW - textX - 16.0);
    self.titleLabel.frame = CGRectMake(textX, 16.0, textW, 38.0);
    self.authorLabel.frame = CGRectMake(textX, 56.0, textW, 18.0);
    self.spinner.frame = CGRectMake(textX, 82.0, 18.0, 18.0);
    CGFloat stX = self.spinner.isAnimating ? (textX + 24.0) : textX;
    self.statusLabel.frame = CGRectMake(stX, 80.0, MAX(60.0, cardW - stX - 16.0), 22.0);
    self.shimmerBar.frame = CGRectMake(textX, 106.0, textW, 3.0);
}

@end

#pragma mark - K93TextReaderViewController

@interface K93TextReaderViewController () <K93ReaderChromeDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, strong, nullable) K93TextDocument *document;
@property (nonatomic, strong, nullable) K93CoreTextPaginator *paginator;
@property (nonatomic, strong) K93TextPageView *pageView;
@property (nonatomic, strong) K93BookLoadingCardView *loadingCard;
@property (nonatomic, strong) K93ReaderChrome *chrome;
@property (nonatomic, strong) UILongPressGestureRecognizer *selectionLongPressRecognizer;
@property (nonatomic, strong) UITapGestureRecognizer *selectionTapRecognizer;
@property (nonatomic, strong) NSArray<K93Highlight *> *bookHighlights;
@property (nonatomic, assign) NSInteger currentPageIndex;
@property (nonatomic, assign) NSInteger currentChapterIndex;
@property (nonatomic, assign) NSInteger anchorChapterCharOffset;
@property (nonatomic, assign) NSInteger anchorCharOffset;
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, assign) BOOL documentLoaded;
@property (nonatomic, assign) BOOL openStarted;
@property (nonatomic, assign) NSUInteger openGeneration;
@property (nonatomic, assign) NSUInteger reflowGeneration;

/* v0.6.0 CoreText selection, two-tap Range mode, jump-back stack & ephemeral FTS4 state */
@property (nonatomic, assign) NSInteger selectionChapterIndex;
@property (nonatomic, assign) NSRange selectionRange;
@property (nonatomic, copy) NSString *selectedText;
@property (nonatomic, strong, nullable) K93Highlight *activeHighlight;
@property (nonatomic, assign) BOOL awaitingRangeEndTap;
@property (nonatomic, assign) NSInteger rangeAnchorChapterIndex;
@property (nonatomic, assign) NSRange rangeAnchorRange;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *jumpBackStack;
@property (nonatomic, assign) BOOL activeBookFTSIndexed;
@property (nonatomic, assign) BOOL enteredReaderNotified;
@end

@implementation K93TextReaderViewController

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _book = [book copy];
        _anchorCharOffset = MAX(0, book.charOffset);
        _currentPageIndex = MAX(0, book.currentPage);
        _currentChapterIndex = MAX(0, book.currentChapter);
        _anchorChapterCharOffset = 0;
        _bookHighlights = @[];
        _selectionChapterIndex = -1;
        _selectionRange = NSMakeRange(NSNotFound, 0);
        _selectedText = @"";
        _rangeAnchorChapterIndex = -1;
        _rangeAnchorRange = NSMakeRange(NSNotFound, 0);
        _jumpBackStack = [NSMutableArray array];
    }
    return self;
}

- (K93BookSettings *)loadEffectiveSettingsForBookId:(int64_t)bookId {
    K93Database *db = [K93Database sharedDatabase];
    if (bookId > 0 && [db hasSavedSettingsForBookId:bookId]) {
        K93BookSettings *perBook = [db settingsForBookId:bookId];
        if (perBook) {
            perBook.rememberPerBook = YES;
            return perBook;
        }
    }

    K93BookSettings *s = [K93BookSettings defaultSettingsForBookId:bookId];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    s.themeMode = [K93Theme savedGlobalThemeMode];
    NSString *savedFont = [ud stringForKey:kK93GlobalFontFamilyKey];
    if (savedFont.length > 0) {
        s.fontFamily = [K93FontManager normalizedFontFamily:savedFont];
    } else {
        s.fontFamily = [K93FontManager defaultFontFamily];
    }
    if ([ud objectForKey:kK93GlobalFontSizeKey]) {
        CGFloat fs = (CGFloat)[ud doubleForKey:kK93GlobalFontSizeKey];
        if (fs >= 12.0 && fs <= 34.0) s.fontSize = fs;
    }
    if ([ud objectForKey:kK93GlobalLineHeightKey]) {
        CGFloat lh = (CGFloat)[ud doubleForKey:kK93GlobalLineHeightKey];
        if (lh >= 1.1 && lh <= 1.8) s.lineHeight = lh;
    }
    if ([ud objectForKey:kK93GlobalMarginHKey]) {
        CGFloat mh = (CGFloat)[ud doubleForKey:kK93GlobalMarginHKey];
        if (mh >= 16.0 && mh <= 120.0) s.marginHorizontal = mh;
    }
    if ([ud objectForKey:kK93GlobalMarginVKey]) {
        CGFloat mv = (CGFloat)[ud doubleForKey:kK93GlobalMarginVKey];
        if (mv >= 16.0 && mv <= 100.0) s.marginVertical = mv;
    }
    if ([ud objectForKey:kK93GlobalAlignmentKey]) {
        NSInteger al = [ud integerForKey:kK93GlobalAlignmentKey];
        s.textAlignment = (al == K93TextAlignmentJustified) ? K93TextAlignmentJustified : K93TextAlignmentLeft;
    }
    if ([ud objectForKey:kK93GlobalColumnModeKey]) {
        NSInteger cm = [ud integerForKey:kK93GlobalColumnModeKey];
        if (cm >= K93ColumnModeAuto && cm <= K93ColumnModeTwo) {
            s.columnMode = (K93ColumnMode)cm;
        }
    }
    if ([ud objectForKey:kK93GlobalShowFooterKey]) {
        s.showFooter = [ud boolForKey:kK93GlobalShowFooterKey];
    }
    if ([ud objectForKey:kK93GlobalHyphenationKey]) {
        s.hyphenationEnabled = [ud boolForKey:kK93GlobalHyphenationKey];
    }
    if ([ud objectForKey:kK93GlobalOverrideStylesKey]) {
        s.overridePublisherStyles = [ud boolForKey:kK93GlobalOverrideStylesKey];
    }
    if ([ud objectForKey:kK93GlobalParagraphSpacingKey]) {
        CGFloat ps = (CGFloat)[ud doubleForKey:kK93GlobalParagraphSpacingKey];
        if (ps >= 0.0 && ps <= 1.2) s.paragraphSpacing = ps;
    }
    if ([ud objectForKey:kK93GlobalFirstLineIndentKey]) {
        CGFloat fi = (CGFloat)[ud doubleForKey:kK93GlobalFirstLineIndentKey];
        if (fi >= 0.0 && fi <= 48.0) s.firstLineIndent = fi;
    }
    if (bookId > 0) {
        s.pairedAudioBookId = [db pairedAudioBookIdForBookId:bookId];
    }
    s.rememberPerBook = NO;
    return s;
}

- (void)saveGlobalTextSettings:(K93BookSettings *)settings {
    if (!settings) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [K93Theme setSavedGlobalThemeMode:settings.themeMode];
    [ud setObject:([K93FontManager normalizedFontFamily:settings.fontFamily]) forKey:kK93GlobalFontFamilyKey];
    [ud setDouble:(double)settings.fontSize forKey:kK93GlobalFontSizeKey];
    [ud setDouble:(double)settings.lineHeight forKey:kK93GlobalLineHeightKey];
    [ud setDouble:(double)settings.marginHorizontal forKey:kK93GlobalMarginHKey];
    [ud setDouble:(double)settings.marginVertical forKey:kK93GlobalMarginVKey];
    [ud setInteger:(NSInteger)settings.textAlignment forKey:kK93GlobalAlignmentKey];
    [ud setInteger:(NSInteger)settings.columnMode forKey:kK93GlobalColumnModeKey];
    [ud setBool:settings.showFooter forKey:kK93GlobalShowFooterKey];
    [ud setBool:settings.hyphenationEnabled forKey:kK93GlobalHyphenationKey];
    [ud setBool:settings.overridePublisherStyles forKey:kK93GlobalOverrideStylesKey];
    [ud setDouble:(double)settings.paragraphSpacing forKey:kK93GlobalParagraphSpacingKey];
    [ud setDouble:(double)settings.firstLineIndent forKey:kK93GlobalFirstLineIndentKey];
}

- (void)persistCurrentSettings:(K93BookSettings *)settings {
    if (!settings) return;
    K93Database *db = [K93Database sharedDatabase];
    int64_t preservedAudioId = (self.book.bookId > 0)
        ? [db pairedAudioBookIdForBookId:self.book.bookId]
        : settings.pairedAudioBookId;
    if (preservedAudioId > 0 && settings.pairedAudioBookId <= 0) {
        settings.pairedAudioBookId = preservedAudioId;
    }
    if (settings.rememberPerBook) {
        [db saveSettings:settings];
    } else {
        [self saveGlobalTextSettings:settings];
        if (self.book.bookId > 0) {
            [db deleteSettingsForBookId:self.book.bookId];
            if (preservedAudioId > 0) {
                [db updatePairedAudioBookId:preservedAudioId forBookId:self.book.bookId];
            }
        }
    }
}

- (void)updateChromeColumnGeometryAndTicks {
    CGRect pageBounds = self.pageView.bounds;
    if (pageBounds.size.width >= 40.0 && pageBounds.size.height >= 40.0) {
        CGFloat colInset = 0.0;
        CGFloat colWidth = 0.0;
        if (self.paginator) {
            [self.paginator textColumnHorizontalSpanForBounds:pageBounds outInset:&colInset outWidth:&colWidth];
            [self.chrome setFooterColumnHorizontalInset:colInset width:colWidth];
            [self.chrome setChapterTickPositions:[self.paginator levelOneChapterTickFractions]];
        } else {
            K93TextLayoutConfig *cfg = [self buildLayoutConfigForViewport:pageBounds.size];
            if ([cfg resolvedColumnCount] == 2 && pageBounds.size.width > pageBounds.size.height) {
                [self.chrome setFooterColumnHorizontalInset:56.0 width:MAX(120.0, pageBounds.size.width - 112.0)];
            } else {
                CGFloat w = MAX(120.0, floor(pageBounds.size.width - cfg.marginHorizontal * 2.0));
                CGFloat inset = floor((pageBounds.size.width - w) * 0.5);
                [self.chrome setFooterColumnHorizontalInset:inset width:w];
            }
        }
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.settings = [self loadEffectiveSettingsForBookId:self.book.bookId];
    [K93FontManager registerActiveCustomFontIfNeeded:self.settings.fontFamily];
    self.bookHighlights = [[K93Database sharedDatabase] highlightsForBookId:self.book.bookId] ?: @[];

    self.pageView = [[K93TextPageView alloc] initWithFrame:self.view.bounds];
    __weak typeof(self) weakSelf = self;
    self.pageView.onTapMarginNote = ^(K93Highlight *highlight) {
        __strong typeof(weakSelf) s = weakSelf;
        if (s && highlight) {
            [s clearActiveSelectionAnimated:NO];
            [s presentNoteEditorForHighlight:highlight];
        }
    };
    [self.view addSubview:self.pageView];

    self.loadingCard = [[K93BookLoadingCardView alloc] initWithFrame:self.view.bounds];
    [self.loadingCard configureWithBook:self.book];
    [self.view addSubview:self.loadingCard];
    [self.loadingCard startShimmer];

    [[K93LibraryManager sharedManager] coverImageForBook:self.book
                                              targetSize:CGSizeMake(116.0, 176.0)
                                              completion:^(UIImage *image) {
        __strong typeof(weakSelf) s = weakSelf;
        if (s && image) {
            [s.loadingCard setCoverImage:image];
        }
    }];

    self.chrome = [[K93ReaderChrome alloc] init];
    self.chrome.delegate = self;
    self.chrome.footerVisible = self.settings.showFooter;
    NSNumber *fmPref = [[NSUserDefaults standardUserDefaults] objectForKey:kK93TextFooterDisplayModeKey];
    if (fmPref != nil) {
        NSInteger rawMode = [fmPref integerValue];
        if (rawMode >= K93FooterDisplayModeFull && rawMode <= K93FooterDisplayModeHidden) {
            self.chrome.footerDisplayMode = (K93FooterDisplayMode)rawMode;
        }
    }
    NSNumber *pbPref = [[NSUserDefaults standardUserDefaults] objectForKey:kK93TextShowProgressBarKey];
    self.chrome.showProgressBar = pbPref ? [pbPref boolValue] : YES;
    self.chrome.showHighlightButton = YES;
    self.chrome.showSearchButton = YES;
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    self.chrome.showDictionaryButton = [reg isModuleEnabled:K93ModuleIdDictionary];
    self.chrome.showSyncButton = [reg isModuleEnabled:K93ModuleIdKoSync];
    [self.chrome attachToView:self.view];
    [self.chrome setBookTitle:(self.book.title.length > 0 ? self.book.title : self.book.fileName)];
    [self refreshPairedAudioButton];

    /* 0.35s zero-lag CoreText long-press selection recognizer */
    self.selectionLongPressRecognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                      action:@selector(handleLongPressSelection:)];
    self.selectionLongPressRecognizer.minimumPressDuration = 0.35;
    self.selectionLongPressRecognizer.delegate = self;
    [self.pageView addGestureRecognizer:self.selectionLongPressRecognizer];

    /* Handles two-tap Range completion, dismissing selection, and tapping saved highlights */
    self.selectionTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(handleSelectionTap:)];
    self.selectionTapRecognizer.delegate = self;
    [self.pageView addGestureRecognizer:self.selectionTapRecognizer];
    if (self.chrome.tapRecognizer) {
        [self.chrome.tapRecognizer requireGestureRecognizerToFail:self.selectionTapRecognizer];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleModuleRegistryChanged:)
                                                 name:K93ModuleRegistryDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryTierNotification:)
                                                 name:K93MemoryCoordinatorDidTriggerTierNotification
                                               object:nil];

    [self applyThemeColors];
}

- (void)refreshPairedAudioButton {
    int64_t audioId = (self.book.bookId > 0)
        ? [[K93Database sharedDatabase] pairedAudioBookIdForBookId:self.book.bookId]
        : 0;
    self.settings.pairedAudioBookId = audioId;
    BOOL hasValidAudio = NO;
    if (audioId > 0) {
        K93Book *audioBook = [[K93Database sharedDatabase] bookForId:audioId];
        if (audioBook != nil && K93BookFormatIsAudiobook(audioBook.format)) {
            hasValidAudio = YES;
        }
    }
    self.chrome.showAudioButton = hasValidAudio;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    [self refreshPairedAudioButton];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.enteredReaderNotified) {
        self.enteredReaderNotified = YES;
        [[K93MemoryCoordinator sharedCoordinator] notifyDidEnterReader];
    }
    if (self.documentLoaded && self.book.bookId > 0 && self.paginator && self.paginator.totalPageCount > 0) {
        [[K93ReadingStatsTracker sharedTracker] beginPage:self.currentPageIndex
                                               totalPages:self.paginator.totalPageCount
                                                forBookId:self.book.bookId];
    }
    [self beginAsyncOpenIfNeeded];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self clearActiveSelectionAnimated:NO];
    [self persistProgress];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) {
        [[K93ReadingStatsTracker sharedTracker] endCurrentPageAndFlush:YES];
        self.openGeneration++;
        self.reflowGeneration++;
        [self.paginator cancelBackgroundPagination];
        [self purgeActiveBookFTSIfNeeded];
    } else {
        [[K93ReadingStatsTracker sharedTracker] endCurrentPageAndFlush:NO];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[K93ReadingStatsTracker sharedTracker] endCurrentPageAndFlush:YES];
    self.openGeneration++;
    self.reflowGeneration++;
    [self.paginator cancelBackgroundPagination];
    [self purgeActiveBookFTSIfNeeded];
    [self.pageView invalidateFrameCache];
    [self.chrome detach];
    [self.paginator clearCaches];
}

- (void)handleModuleRegistryChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        self.chrome.showDictionaryButton = [reg isModuleEnabled:K93ModuleIdDictionary];
        self.chrome.showSyncButton = [reg isModuleEnabled:K93ModuleIdKoSync];
    });
}

- (void)handleMemoryTierNotification:(NSNotification *)note {
    NSNumber *tierNum = note.userInfo[K93MemoryCoordinatorTierKey];
    K93MemoryTier tier = tierNum ? (K93MemoryTier)tierNum.integerValue : K93MemoryTier2;
    if (tier >= K93MemoryTier2) {
        [self purgeActiveBookFTSIfNeeded];
        [self.paginator clearCaches];
        if ([NSThread isMainThread]) {
            [self.pageView invalidateFrameCache];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self.pageView invalidateFrameCache];
            });
        }
    }
}

- (BOOL)prefersStatusBarHidden {
    return !self.chrome.isHUDVisible;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return [K93Theme themeForMode:self.settings.themeMode].statusBarStyle;
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [self purgeActiveBookFTSIfNeeded];
    [self.pageView invalidateFrameCache];
    [self.paginator clearCaches];
}

- (CGRect)pageFrameForBounds:(CGRect)bounds {
    CGFloat footerH = self.settings.showFooter ? 24.0 : 0.0;
    return CGRectMake(0.0, 0.0, CGRectGetWidth(bounds), MAX(120.0, CGRectGetHeight(bounds) - footerH));
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGRect pageFrame = [self pageFrameForBounds:bounds];
    self.pageView.frame = pageFrame;
    self.loadingCard.frame = pageFrame;
    [self updateChromeColumnGeometryAndTicks];
    [self.chrome layoutInBounds:bounds];

    if (!self.openStarted && pageFrame.size.width >= 40.0 && pageFrame.size.height >= 40.0) {
        [self beginAsyncOpenIfNeeded];
    } else if (self.documentLoaded && !CGSizeEqualToSize(self.lastViewportSize, pageFrame.size)) {
        self.lastViewportSize = pageFrame.size;
        [self clearActiveSelectionAnimated:NO];
        [self reflowPreservingPosition];
    }
}

- (void)applyThemeColors {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.backgroundColor;
    self.pageView.theme = theme;
    self.pageView.pageBackgroundColor = theme.backgroundColor;
    self.pageView.backgroundColor = theme.backgroundColor;
    [self.pageView updateOverlayLayers];
    [self.loadingCard applyTheme:theme];
    [self.chrome applyTheme:theme];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (K93TextLayoutConfig *)buildLayoutConfigForViewport:(CGSize)viewportSize {
    K93TextLayoutConfig *cfg = [K93TextLayoutConfig configFromSettings:self.settings viewportSize:viewportSize];
    [[K93Theme themeForMode:self.settings.themeMode] applyToTextLayoutConfig:cfg];
    return cfg;
}

#pragma mark - Zero-Lag Async Chapter-First Open & Lazy Reflow

- (void)beginAsyncOpenIfNeeded {
    if (self.openStarted) return;
    CGRect pageFrame = [self pageFrameForBounds:self.view.bounds];
    CGSize vp = pageFrame.size;
    if (vp.width < 40.0 || vp.height < 40.0) return;

    self.openStarted = YES;
    self.lastViewportSize = vp;
    NSUInteger gen = ++self.openGeneration;
    NSInteger targetChapter = MAX(0, self.book.currentChapter);
    K93TextLayoutConfig *cfg = [self buildLayoutConfigForViewport:vp];

    __weak typeof(self) weakSelf = self;
    [K93CoreTextPaginator openBookAsync:self.book
                               database:[K93Database sharedDatabase]
                                 config:cfg
                          targetChapter:targetChapter
                             readyBlock:^(K93CoreTextPaginator *paginator, NSError *error) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.openGeneration != gen) {
            [paginator cancelBackgroundPagination];
            return;
        }
        if (error || !paginator || paginator.totalPageCount <= 0) {
            [s.loadingCard showErrorMessage:(error.localizedDescription ?: @"Unable to parse document.")];
            return;
        }

        s.paginator = paginator;
        s.document = paginator.document;
        s.pageView.paginator = paginator;
        s.documentLoaded = YES;

        if (s.document.title.length > 0) {
            [s.chrome setBookTitle:s.document.title];
        }

        /* Restore saved position in targetChapter immediately without blocking. */
        NSInteger initialPage = 0;
        if (s.anchorCharOffset > 0) {
            NSInteger candidate = [paginator globalPageIndexForGlobalCharOffset:s.anchorCharOffset];
            K93PageSlice *candSlice = (candidate >= 0) ? [paginator pageSliceAtIndex:candidate] : nil;
            if (candSlice && (targetChapter == 0 || candSlice.chapterIndex == targetChapter)) {
                initialPage = candidate;
            } else if (targetChapter > 0) {
                initialPage = [paginator firstGlobalPageIndexForChapter:targetChapter];
            }
        } else if (targetChapter > 0) {
            initialPage = [paginator firstGlobalPageIndexForChapter:targetChapter];
        } else if (s.book.currentPage > 0 && s.book.currentPage < paginator.totalPageCount) {
            initialPage = s.book.currentPage;
        }

        if (initialPage < 0) initialPage = 0;
        if (initialPage >= paginator.totalPageCount) {
            initialPage = paginator.totalPageCount - 1;
        }
        s.currentPageIndex = initialPage;

        [s.loadingCard stopShimmer];
        [UIView animateWithDuration:0.18 animations:^{
            s.loadingCard.alpha = 0.0;
        } completion:^(BOOL finished) {
            (void)finished;
            s.loadingCard.hidden = YES;
        }];

        [s refreshCurrentPageDisplay];

        /* If viewport rotated while opening asynchronously, trigger clean reflow now. */
        CGRect currentPF = [s pageFrameForBounds:s.view.bounds];
        if (!CGSizeEqualToSize(s.lastViewportSize, currentPF.size) &&
            currentPF.size.width >= 40.0 && currentPF.size.height >= 40.0) {
            s.lastViewportSize = currentPF.size;
            [s reflowPreservingPosition];
        }
    } progressBlock:^(NSInteger totalPageCount, NSInteger paginatedChapters, NSInteger totalChapters, BOOL finished) {
        (void)paginatedChapters;
        (void)totalChapters;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.openGeneration != gen || !s.paginator) return;
        [s handleBackgroundPaginationProgressWithTotalPages:totalPageCount finished:finished];
    }];
}

- (void)handleBackgroundPaginationProgressWithTotalPages:(NSInteger)totalPageCount finished:(BOOL)finished {
    if (!self.paginator || totalPageCount <= 0) return;

    /* Preserve exact visible page inside currentChapter without jumping as earlier chapters paginate. */
    NSInteger remapped = [self.paginator globalPageIndexForChapter:self.currentChapterIndex
                                               charOffsetInChapter:self.anchorChapterCharOffset];
    if (remapped >= 0 && remapped < totalPageCount) {
        self.currentPageIndex = remapped;
        self.pageView.pageIndex = remapped;
        self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:remapped];
        [self.pageView invalidateFrameCache];
        [self.pageView updateOverlayLayers];
    }

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    [self updateChromeColumnGeometryAndTicks];
    [self.chrome updatePageIndex:self.currentPageIndex
                      totalPages:MAX(1, totalPageCount)
                   isApproximate:!finished
                    chapterTitle:slice.chapterTitle];

    if (finished) {
        [self persistProgress];
    }
}

- (void)reflowPreservingPosition {
    if (!self.paginator) return;
    CGSize vp = self.pageView.bounds.size;
    if (vp.width < 40.0 || vp.height < 40.0) return;

    if (self.paginator.totalPageCount > 0) {
        K93PageSlice *curSlice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
        if (curSlice) {
            NSInteger sStart = (NSInteger)curSlice.attributedRange.location;
            NSInteger sEnd = sStart + (NSInteger)curSlice.attributedRange.length;
            BOOL anchorInsideSlice = (curSlice.chapterIndex == self.currentChapterIndex &&
                                      self.anchorChapterCharOffset >= sStart &&
                                      self.anchorChapterCharOffset < sEnd);
            if (!anchorInsideSlice) {
                self.currentChapterIndex = MAX(0, curSlice.chapterIndex);
                self.anchorChapterCharOffset = sStart;
            }
        }
        self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:self.currentPageIndex];
    }

    NSUInteger rGen = ++self.reflowGeneration;
    [self.paginator cancelBackgroundPagination];
    [self.pageView invalidateFrameCache];

    K93TextLayoutConfig *cfg = [self buildLayoutConfigForViewport:vp];
    NSInteger targetChap = MAX(0, self.currentChapterIndex);

    __weak typeof(self) weakSelf = self;
    [self.paginator paginateConfig:cfg
                     targetChapter:targetChap
                startBackgroundAll:YES
                     progressBlock:^(NSInteger totalPageCount, NSInteger paginatedChapters, NSInteger totalChapters, BOOL finished) {
        (void)paginatedChapters;
        (void)totalChapters;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.reflowGeneration != rGen || !s.paginator) return;
        [s handleBackgroundPaginationProgressWithTotalPages:totalPageCount finished:finished];
    }];

    NSInteger restored = [self.paginator globalPageIndexForChapter:targetChap
                                               charOffsetInChapter:self.anchorChapterCharOffset];
    if (restored < 0) {
        restored = [self.paginator globalPageIndexForGlobalCharOffset:self.anchorCharOffset];
    }
    if (restored < 0) restored = 0;
    if (self.paginator.totalPageCount > 0 && restored >= self.paginator.totalPageCount) {
        restored = self.paginator.totalPageCount - 1;
    }
    self.currentPageIndex = restored;
    [self refreshCurrentPageDisplayPreservingAnchor:YES];
}

- (void)applyInstantThemeSwitch:(K93ThemeMode)themeMode {
    self.settings.themeMode = themeMode;
    [K93Theme setSavedGlobalThemeMode:themeMode];
    [self persistCurrentSettings:self.settings];
    [self applyThemeColors];

    if (self.paginator && self.documentLoaded) {
        CGSize vp = self.pageView.bounds.size;
        if (vp.width >= 40.0 && vp.height >= 40.0) {
            K93TextLayoutConfig *cfg = [self buildLayoutConfigForViewport:vp];
            [self.paginator updateThemeConfig:cfg];
            [self.pageView invalidateFrameCache];
            [self.pageView setNeedsDisplay];
            [self.pageView updateOverlayLayers];
        }
    }
}

- (void)refreshCurrentPageDisplay {
    [self refreshCurrentPageDisplayPreservingAnchor:NO];
}

- (void)refreshCurrentPageDisplayPreservingAnchor:(BOOL)preserveAnchor {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    self.currentPageIndex = MAX(0, MIN(self.currentPageIndex, self.paginator.totalPageCount - 1));
    self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:self.currentPageIndex];

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    if (slice) {
        NSInteger sStart = (NSInteger)slice.attributedRange.location;
        NSInteger sEnd = sStart + (NSInteger)slice.attributedRange.length;
        BOOL keepExisting = (preserveAnchor &&
                             slice.chapterIndex == self.currentChapterIndex &&
                             self.anchorChapterCharOffset >= sStart &&
                             self.anchorChapterCharOffset < sEnd);
        if (!keepExisting) {
            self.currentChapterIndex = MAX(0, slice.chapterIndex);
            self.anchorChapterCharOffset = sStart;
        }
    }

    self.pageView.pageIndex = self.currentPageIndex;
    self.pageView.highlights = self.bookHighlights;
    [self.pageView invalidateFrameCache];
    [self.pageView setNeedsDisplay];
    [self.pageView updateOverlayLayers];

    [self updateChromeColumnGeometryAndTicks];
    [self.chrome updatePageIndex:self.currentPageIndex
                      totalPages:self.paginator.totalPageCount
                   isApproximate:!self.paginator.isPaginationComplete
                    chapterTitle:slice.chapterTitle];
    [self updateBookmarkIndicator];
    [self persistProgress];
    if (self.book.bookId > 0 && self.paginator && self.paginator.totalPageCount > 0) {
        [[K93ReadingStatsTracker sharedTracker] beginPage:self.currentPageIndex
                                               totalPages:self.paginator.totalPageCount
                                                forBookId:self.book.bookId];
    }
}

- (void)updateBookmarkIndicator {
    NSArray<K93Bookmark *> *bms = [[K93Database sharedDatabase] bookmarksForBookId:self.book.bookId];
    BOOL found = NO;
    for (K93Bookmark *bm in bms) {
        if (bm.pageIndex == self.currentPageIndex) {
            found = YES;
            break;
        }
    }
    self.chrome.currentPageBookmarked = found;
}

- (void)persistProgress {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    double progress = (double)(self.currentPageIndex + 1) / (double)self.paginator.totalPageCount;
    [[K93Database sharedDatabase] updateProgressForBookId:self.book.bookId
                                              currentPage:self.currentPageIndex
                                               totalPages:self.paginator.totalPageCount
                                           currentChapter:(slice ? slice.chapterIndex : self.currentChapterIndex)
                                               charOffset:self.anchorCharOffset
                                                 progress:progress];
}

- (void)goToPageIndex:(NSInteger)pageIndex {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    [self clearActiveSelectionAnimated:NO];
    NSInteger clamped = MAX(0, MIN(pageIndex, self.paginator.totalPageCount - 1));
    self.currentPageIndex = clamped;
    [self refreshCurrentPageDisplay];
}

#pragma mark - Jump-Back Navigation Stack ("< Return to p. X")

- (void)jumpToPageIndex:(NSInteger)targetPage pushReturnOrigin:(BOOL)pushOrigin {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(targetPage, self.paginator.totalPageCount - 1));
    if (pushOrigin && clamped != self.currentPageIndex) {
        NSNumber *originNum = @(self.currentPageIndex);
        if (self.jumpBackStack.count == 0 || ![self.jumpBackStack.lastObject isEqualToNumber:originNum]) {
            [self.jumpBackStack addObject:originNum];
            if (self.jumpBackStack.count > 16) {
                [self.jumpBackStack removeObjectAtIndex:0];
            }
        }
        [self updateJumpBackPillFromStack];
    }
    [self goToPageIndex:clamped];
}

- (void)updateJumpBackPillFromStack {
    if (self.jumpBackStack.count == 0) {
        [self.chrome hideJumpBackPillAnimated:YES];
        return;
    }
    NSInteger originPage = [self.jumpBackStack.lastObject integerValue];
    [self.chrome showJumpBackPillForPageIndex:originPage];
}

- (void)readerChromeDidTapJumpBack:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.jumpBackStack.count == 0) return;
    NSInteger originPage = [self.jumpBackStack.lastObject integerValue];
    [self.jumpBackStack removeLastObject];
    [self goToPageIndex:originPage];
    if (self.jumpBackStack.count > 0) {
        [self updateJumpBackPillFromStack];
    }
}

- (void)readerChromeDidDismissJumpBack:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self.jumpBackStack removeAllObjects];
}

#pragma mark - Zero-Lag CoreText Word, Sentence & Two-Tap Range Selection

- (BOOL)hasActiveSelection {
    return (self.selectionChapterIndex >= 0 &&
            self.selectionRange.location != NSNotFound &&
            self.selectionRange.length > 0);
}

- (void)clearActiveSelectionAnimated:(BOOL)animated {
    self.selectionChapterIndex = -1;
    self.selectionRange = NSMakeRange(NSNotFound, 0);
    self.selectedText = @"";
    self.activeHighlight = nil;
    self.awaitingRangeEndTap = NO;
    self.rangeAnchorChapterIndex = -1;
    self.rangeAnchorRange = NSMakeRange(NSNotFound, 0);

    self.pageView.selectionChapterIndex = -1;
    self.pageView.selectionRange = NSMakeRange(NSNotFound, 0);
    self.pageView.selectionColorSlot = -1;
    [self.pageView updateOverlayLayers];

    [self.chrome hideSelectionBarAnimated:animated];
    [self.chrome hideRangeSelectionBannerAnimated:animated];
}

- (void)presentSelectionBarForCurrentSelection {
    if (![self hasActiveSelection]) return;

    self.pageView.selectionChapterIndex = self.selectionChapterIndex;
    self.pageView.selectionRange = self.selectionRange;
    NSInteger activeSlot = self.activeHighlight ? k93_highlightColorSlotForHex(self.activeHighlight.colorHex) : -1;
    self.pageView.selectionColorSlot = activeSlot;
    [self.pageView updateOverlayLayers];

    CGRect selRectInPage = [self.pageView boundingRectForChapterRange:self.selectionRange
                                                       inChapterIndex:self.selectionChapterIndex];
    CGRect anchorInView = CGRectIsEmpty(selRectInPage)
        ? CGRectMake(CGRectGetMidX(self.view.bounds) - 40.0, CGRectGetMidY(self.view.bounds) - 16.0, 80.0, 32.0)
        : [self.pageView convertRect:selRectInPage toView:self.view];

    BOOL showDefine = [[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdDictionary];
    [self.chrome showSelectionBarAnchoredToRect:anchorInView
                                     showDefine:showDefine
                              existingHighlight:(self.activeHighlight != nil)
                             selectedColorIndex:activeSlot];
}

- (void)handleLongPressSelection:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    if (!self.documentLoaded || !self.paginator) return;
    if (self.chrome.isHUDVisible) return;

    self.awaitingRangeEndTap = NO;
    [self.chrome hideRangeSelectionBannerAnimated:NO];

    CGPoint pt = [gr locationInView:self.pageView];
    NSInteger chIdx = -1;
    NSUInteger hitChar = [self.pageView hitTestChapterCharIndexAtPoint:pt outChapterIndex:&chIdx];
    if (hitChar == NSNotFound || chIdx < 0) return;

    NSAttributedString *chapterAttr = [self.paginator attributedStringForChapter:chIdx];
    NSString *chapterText = chapterAttr.string;
    if (chapterText.length == 0 || hitChar >= chapterText.length) return;

    NSRange wordRange = k93_tokenizeRangeInString(chapterText, hitChar, kCFStringTokenizerUnitWord);
    if (wordRange.location == NSNotFound || wordRange.length == 0 || NSMaxRange(wordRange) > chapterText.length) {
        return;
    }

    self.selectionChapterIndex = chIdx;
    self.selectionRange = wordRange;
    self.selectedText = k93_cleanSelectedText([chapterText substringWithRange:wordRange]);
    self.activeHighlight = nil;

    [self presentSelectionBarForCurrentSelection];
}

- (void)handleSelectionTap:(UITapGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    CGPoint pt = [gr locationInView:self.pageView];

    if (self.awaitingRangeEndTap) {
        NSInteger endCh = -1;
        NSUInteger endChar = [self.pageView hitTestChapterCharIndexAtPoint:pt outChapterIndex:&endCh];
        if (endChar == NSNotFound || endCh < 0 || endCh != self.rangeAnchorChapterIndex) {
            [self.chrome showToastMessage:@"Tap a word on this page"];
            return;
        }
        NSAttributedString *chapterAttr = [self.paginator attributedStringForChapter:endCh];
        NSString *chapterText = chapterAttr.string;
        if (chapterText.length == 0 || endChar >= chapterText.length) return;

        NSRange endWord = k93_tokenizeRangeInString(chapterText, endChar, kCFStringTokenizerUnitWord);
        if (endWord.location == NSNotFound || endWord.length == 0) {
            endWord = NSMakeRange(endChar, 1);
        }

        NSUInteger spanStart = MIN(self.rangeAnchorRange.location, endWord.location);
        NSUInteger spanEnd = MAX(NSMaxRange(self.rangeAnchorRange), NSMaxRange(endWord));
        spanEnd = MIN(spanEnd, chapterText.length);
        if (spanEnd <= spanStart) return;

        self.awaitingRangeEndTap = NO;
        [self.chrome hideRangeSelectionBannerAnimated:YES];

        self.selectionChapterIndex = endCh;
        self.selectionRange = NSMakeRange(spanStart, spanEnd - spanStart);
        self.selectedText = k93_cleanSelectedText([chapterText substringWithRange:self.selectionRange]);
        self.activeHighlight = nil;
        [self presentSelectionBarForCurrentSelection];
        return;
    }

    if ([self hasActiveSelection]) {
        [self clearActiveSelectionAnimated:YES];
        return;
    }

    K93Highlight *hitHighlight = [self.pageView savedHighlightAtPoint:pt];
    if (hitHighlight) {
        self.selectionChapterIndex = hitHighlight.chapterIndex;
        self.selectionRange = NSMakeRange((NSUInteger)MAX(0, hitHighlight.charOffset),
                                          (NSUInteger)MAX(0, hitHighlight.charLength));
        self.selectedText = hitHighlight.selectedText ?: @"";
        self.activeHighlight = hitHighlight;
        [self presentSelectionBarForCurrentSelection];
    }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer == self.selectionLongPressRecognizer) {
        return self.documentLoaded && !self.chrome.isHUDVisible;
    }
    if (gestureRecognizer == self.selectionTapRecognizer) {
        if (self.awaitingRangeEndTap || [self hasActiveSelection]) {
            return YES;
        }
        if (self.documentLoaded && !self.chrome.isHUDVisible) {
            CGPoint pt = [gestureRecognizer locationInView:self.pageView];
            return ([self.pageView savedHighlightAtPoint:pt] != nil);
        }
        return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    (void)gestureRecognizer;
    UIView *v = touch.view;
    while (v != nil && v != self.view) {
        if ([v isKindOfClass:[UIControl class]]) {
            return NO;
        }
        v = v.superview;
    }
    return YES;
}

- (void)reloadHighlightsAndOverlays {
    self.bookHighlights = [[K93Database sharedDatabase] highlightsForBookId:self.book.bookId] ?: @[];
    self.pageView.highlights = self.bookHighlights;
    [self.pageView updateOverlayLayers];
}

- (void)saveSelectionHighlightWithColorSlot:(NSInteger)colorSlot note:(nullable NSString *)note {
    if (![self hasActiveSelection]) return;

    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    NSArray<NSString *> *hexes = theme.highlightColorHexes;
    NSInteger clampedSlot = (colorSlot >= 0 && (NSUInteger)colorSlot < hexes.count) ? colorSlot : 0;
    NSString *colorHex = (hexes.count > 0) ? hexes[(NSUInteger)clampedSlot] : @"#F5E18C";
    K93Database *db = [K93Database sharedDatabase];

    if (self.activeHighlight != nil) {
        K93Highlight *replacement = [self.activeHighlight copy];
        replacement.highlightId = 0;
        replacement.colorHex = colorHex;
        if (note != nil) {
            replacement.note = note;
        }
        [db deleteHighlightWithId:self.activeHighlight.highlightId];
        K93Highlight *saved = [db addHighlight:replacement];
        self.activeHighlight = saved;
        [self reloadHighlightsAndOverlays];
        [self clearActiveSelectionAnimated:YES];
        [self.chrome showToastMessage:(note != nil ? @"Note saved" : @"Highlight updated")];
        return;
    }

    K93Highlight *hl = [[K93Highlight alloc] init];
    hl.bookId = self.book.bookId;
    hl.chapterIndex = self.selectionChapterIndex;
    hl.charOffset = (NSInteger)self.selectionRange.location;
    hl.charLength = (NSInteger)self.selectionRange.length;
    hl.pageIndex = self.currentPageIndex;
    hl.selectedText = (self.selectedText.length > 0) ? self.selectedText : @"";
    hl.note = note ?: @"";
    hl.colorHex = colorHex;
    [db addHighlight:hl];
    [self reloadHighlightsAndOverlays];
    [self clearActiveSelectionAnimated:YES];
    [self.chrome showToastMessage:(note.length > 0 ? @"Note saved" : @"Highlight saved")];
}

- (void)presentNoteEditorForCurrentSelection {
    if (![self hasActiveSelection]) return;

    NSString *quote = self.selectedText ?: @"";
    if (quote.length > 140) {
        quote = [[quote substringToIndex:140] stringByAppendingString:@"..."];
    }
    NSString *existingNote = self.activeHighlight.note ?: @"";
    NSInteger existingSlot = self.activeHighlight ? k93_highlightColorSlotForHex(self.activeHighlight.colorHex) : 0;

    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:(existingNote.length > 0 ? @"Edit Note" : @"Add Note")
                                            message:quote
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Write a note...";
        tf.text = existingNote;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        NSString *noteText = alert.textFields.firstObject.text ?: @"";
        if (s.activeHighlight != nil) {
            [[K93Database sharedDatabase] updateHighlightNote:noteText forHighlightId:s.activeHighlight.highlightId];
            [s reloadHighlightsAndOverlays];
            [s clearActiveSelectionAnimated:YES];
            [s.chrome showToastMessage:@"Note saved"];
        } else {
            [s saveSelectionHighlightWithColorSlot:existingSlot note:noteText];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentNoteEditorForHighlight:(K93Highlight *)highlight {
    if (!highlight) return;
    NSString *quote = highlight.selectedText ?: @"";
    if (quote.length > 140) {
        quote = [[quote substringToIndex:140] stringByAppendingString:@"..."];
    }

    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Note"
                                            message:quote
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Write a note...";
        tf.text = highlight.note ?: @"";
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];

    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        NSString *updated = alert.textFields.firstObject.text ?: @"";
        [[K93Database sharedDatabase] updateHighlightNote:updated forHighlightId:highlight.highlightId];
        [s reloadHighlightsAndOverlays];
        [s.chrome showToastMessage:(updated.length > 0 ? @"Note saved" : @"Note cleared")];
    }]];

    if (highlight.note.length > 0) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Remove Note" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [[K93Database sharedDatabase] updateHighlightNote:@"" forHighlightId:highlight.highlightId];
            [s reloadHighlightsAndOverlays];
            [s.chrome showToastMessage:@"Note removed"];
        }]];
    }

    [alert addAction:[UIAlertAction actionWithTitle:@"Delete Highlight" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [[K93Database sharedDatabase] deleteHighlightWithId:highlight.highlightId];
        [s reloadHighlightsAndOverlays];
        [s.chrome showToastMessage:@"Highlight removed"];
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didSelectTextAction:(K93SelectionAction)action {
    (void)chrome;
    if (![self hasActiveSelection]) return;

    switch (action) {
        case K93SelectionActionHighlightColor0:
        case K93SelectionActionHighlightColor1:
        case K93SelectionActionHighlightColor2:
        case K93SelectionActionHighlightColor3:
            [self saveSelectionHighlightWithColorSlot:(NSInteger)action note:nil];
            break;

        case K93SelectionActionNote:
            [self presentNoteEditorForCurrentSelection];
            break;

        case K93SelectionActionSentence: {
            NSAttributedString *chapterAttr = [self.paginator attributedStringForChapter:self.selectionChapterIndex];
            NSString *chapterText = chapterAttr.string;
            if (chapterText.length > 0 && self.selectionRange.location < chapterText.length) {
                NSRange sentRange = k93_tokenizeRangeInString(chapterText,
                                                              self.selectionRange.location,
                                                              kCFStringTokenizerUnitSentence);
                if (sentRange.location != NSNotFound && sentRange.length > 0 && NSMaxRange(sentRange) <= chapterText.length) {
                    self.selectionRange = sentRange;
                    self.selectedText = k93_cleanSelectedText([chapterText substringWithRange:sentRange]);
                    self.activeHighlight = nil;
                    [self presentSelectionBarForCurrentSelection];
                }
            }
            break;
        }

        case K93SelectionActionRange: {
            self.rangeAnchorChapterIndex = self.selectionChapterIndex;
            self.rangeAnchorRange = self.selectionRange;
            self.activeHighlight = nil;
            self.awaitingRangeEndTap = YES;
            [self.chrome hideSelectionBarAnimated:YES];
            [self.chrome showRangeSelectionBannerWithMessage:@"Tap ending word"];
            break;
        }

        case K93SelectionActionDefine: {
            NSString *lookupWord = k93_firstCleanWordFromString(self.selectedText);
            [self clearActiveSelectionAnimated:YES];
            [self presentDictionaryLookupForWord:lookupWord];
            break;
        }

        case K93SelectionActionCopy: {
            if (self.selectedText.length > 0) {
                [UIPasteboard generalPasteboard].string = self.selectedText;
            }
            [self clearActiveSelectionAnimated:YES];
            [self.chrome showToastMessage:@"Copied"];
            break;
        }

        case K93SelectionActionDelete: {
            if (self.activeHighlight != nil) {
                [[K93Database sharedDatabase] deleteHighlightWithId:self.activeHighlight.highlightId];
                [self reloadHighlightsAndOverlays];
                [self clearActiveSelectionAnimated:YES];
                [self.chrome showToastMessage:@"Highlight removed"];
            } else {
                [self clearActiveSelectionAnimated:YES];
            }
            break;
        }
    }
}

- (void)readerChromeDidCancelRangeSelection:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self clearActiveSelectionAnimated:YES];
}

#pragma mark - Ephemeral In-Book FTS4 Search (active_book_fts)

- (NSString *)chapterPlainTextMatchingPaginatorForChapter:(K93TextChapter *)ch {
    if (!ch) return @"";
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
    return text;
}

- (void)ensureActiveBookFTSIndexed {
    if (self.activeBookFTSIndexed || !self.document) return;
    K93Database *db = [K93Database sharedDatabase];
    [db purgeActiveBookFTS];

    NSUInteger chCount = self.document.chapters.count;
    for (NSUInteger chIdx = 0; chIdx < chCount; chIdx++) {
        @autoreleasepool {
            K93TextChapter *ch = [self.document ensureChapterLoaded:(NSInteger)chIdx];
            if (!ch) continue;
            NSString *plain = [self chapterPlainTextMatchingPaginatorForChapter:ch];
            if (plain.length > 0) {
                [db indexActiveBookChapter:(NSInteger)chIdx plainText:plain];
            }
        }
    }
    self.activeBookFTSIndexed = YES;
}

- (void)purgeActiveBookFTSIfNeeded {
    if (self.activeBookFTSIndexed) {
        [[K93Database sharedDatabase] purgeActiveBookFTS];
        self.activeBookFTSIndexed = NO;
    }
}

- (NSArray<K93SearchResult *> *)searchActiveBookUsingFTS4:(NSString *)query maxResults:(NSInteger)maxResults {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || !self.paginator || !self.document) return @[];

    [self ensureActiveBookFTSIndexed];

    NSInteger cap = (maxResults > 0) ? maxResults : 60;
    NSArray<K93ActiveBookFTSHit *> *ftsHits = [[K93Database sharedDatabase] searchActiveBookFTS:trimmed limit:cap];
    if (ftsHits.count == 0) {
        return [self.paginator searchText:trimmed maxResults:cap] ?: @[];
    }

    /* Fold query into first normalized token for Polish/Cyrillic block-level page localization */
    char foldedQueryBuf[256];
    const char *rawUTF8 = trimmed.UTF8String;
    size_t foldedLen = rawUTF8 ? k93_fold_utf8(rawUTF8, foldedQueryBuf, sizeof(foldedQueryBuf)) : 0;
    char firstToken[128];
    firstToken[0] = '\0';
    if (foldedLen > 0) {
        const char *sp = strchr(foldedQueryBuf, ' ');
        size_t tokLen = sp ? (size_t)(sp - foldedQueryBuf) : foldedLen;
        if (tokLen >= sizeof(firstToken)) tokLen = sizeof(firstToken) - 1;
        memcpy(firstToken, foldedQueryBuf, tokLen);
        firstToken[tokLen] = '\0';
    }

    NSMutableArray<K93SearchResult *> *results = [NSMutableArray array];
    NSMutableSet<NSNumber *> *visitedChapters = [NSMutableSet set];

    for (K93ActiveBookFTSHit *hit in ftsHits) {
        if ((NSInteger)results.count >= cap) break;
        if ([visitedChapters containsObject:@(hit.chapterIndex)]) continue;
        [visitedChapters addObject:@(hit.chapterIndex)];

        @autoreleasepool {
            K93TextChapter *ch = [self.document ensureChapterLoaded:hit.chapterIndex];
            if (!ch) continue;
            NSString *chTitle = ch.title ?: @"";

            NSUInteger blockOffset = 0;
            NSInteger matchesInChapter = 0;
            NSInteger maxPerChapter = (ftsHits.count <= 3) ? 12 : 4;

            for (K93TextBlock *block in ch.blocks) {
                if ((NSInteger)results.count >= cap || matchesInChapter >= maxPerChapter) break;

                NSUInteger blockLen = 0;
                NSString *blockDisplay = nil;
                if (block.type == K93TextBlockImage && block.imageHref.length > 0) {
                    blockLen = 2;
                } else if (block.type == K93TextBlockHorizontalRule) {
                    blockLen = 2;
                } else if (block.text.length > 0) {
                    NSUInteger prefixLen = 0;
                    if (block.type == K93TextBlockListItem) {
                        if (block.listOrdinal > 0) {
                            prefixLen = [[NSString stringWithFormat:@"%ld. ", (long)block.listOrdinal] length];
                        } else {
                            prefixLen = 2;
                        }
                    }
                    blockLen = prefixLen + block.text.length + 1;
                    blockDisplay = block.text;
                }

                if (blockDisplay.length > 0 && firstToken[0] != '\0') {
                    const char *blkUTF8 = blockDisplay.UTF8String;
                    if (blkUTF8 != NULL) {
                        size_t blkBytes = strlen(blkUTF8);
                        size_t foldCap = blkBytes * 2 + 16;
                        char *foldBuf = (char *)malloc(foldCap);
                        if (foldBuf != NULL) {
                            k93_fold_utf8(blkUTF8, foldBuf, foldCap);
                            char *foundPtr = strstr(foldBuf, firstToken);
                            if (foundPtr != NULL) {
                                NSString *cleanSnip = [[blockDisplay stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
                                                       stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];
                                if (cleanSnip.length > 110) {
                                    cleanSnip = [[cleanSnip substringToIndex:110] stringByAppendingString:@"..."];
                                }
                                K93SearchResult *res = [[K93SearchResult alloc] init];
                                res.chapterIndex = hit.chapterIndex;
                                res.charOffset = (NSInteger)blockOffset;
                                res.matchLength = (NSInteger)trimmed.length;
                                res.pageIndex = [self.paginator globalPageIndexForChapter:hit.chapterIndex
                                                                      charOffsetInChapter:(NSInteger)blockOffset];
                                res.chapterTitle = chTitle;
                                res.snippet = cleanSnip;
                                [results addObject:res];
                                matchesInChapter++;
                            }
                            free(foldBuf);
                        }
                    }
                }

                blockOffset += blockLen;
            }

            if (matchesInChapter == 0 && (NSInteger)results.count < cap) {
                K93SearchResult *fallback = [[K93SearchResult alloc] init];
                fallback.chapterIndex = hit.chapterIndex;
                fallback.charOffset = 0;
                fallback.matchLength = (NSInteger)trimmed.length;
                fallback.pageIndex = [self.paginator firstGlobalPageIndexForChapter:hit.chapterIndex];
                fallback.chapterTitle = chTitle;
                fallback.snippet = (hit.snippet.length > 0) ? hit.snippet : chTitle;
                [results addObject:fallback];
            }
        }
    }

    return results;
}

#pragma mark - Navigation Drawer Helper (TOC / Bookmarks / Highlights / Search)

- (void)presentNavigationDrawerAtSegment:(NSInteger)segmentIndex {
    [self clearActiveSelectionAnimated:NO];
    K93Database *db = [K93Database sharedDatabase];
    K93TOCBookmarksViewController *tocVC =
        [[K93TOCBookmarksViewController alloc] initWithTOCItems:(self.document.tableOfContents ?: @[])
                                                      bookmarks:[db bookmarksForBookId:self.book.bookId]
                                                     highlights:[db highlightsForBookId:self.book.bookId]
                                                  searchEnabled:YES];
    tocVC.theme = [K93Theme themeForMode:self.settings.themeMode];
    tocVC.initialSegmentIndex = segmentIndex;
    tocVC.currentChapterIndex = self.currentChapterIndex;
    tocVC.currentPageIndex = self.currentPageIndex;

    __weak typeof(self) weakSelf = self;
    tocVC.onSelectTOCItem = ^(K93TOCItem *item) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator) return;
        NSInteger page = [s.paginator globalPageIndexForChapter:MAX(0, item.chapterIndex) charOffsetInChapter:0];
        [s jumpToPageIndex:page pushReturnOrigin:YES];
    };
    tocVC.onSelectBookmark = ^(K93Bookmark *bm) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator) return;
        NSInteger page = (bm.charOffset > 0)
            ? [s.paginator globalPageIndexForGlobalCharOffset:bm.charOffset]
            : bm.pageIndex;
        [s jumpToPageIndex:page pushReturnOrigin:YES];
    };
    tocVC.onDeleteBookmark = ^(K93Bookmark *bm) {
        [[K93Database sharedDatabase] deleteBookmarkWithId:bm.bookmarkId];
        [weakSelf updateBookmarkIndicator];
    };
    tocVC.onSelectHighlight = ^(K93Highlight *hl) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator) return;
        NSInteger page = [s.paginator globalPageIndexForChapter:hl.chapterIndex charOffsetInChapter:hl.charOffset];
        [s jumpToPageIndex:page pushReturnOrigin:YES];
    };
    tocVC.onDeleteHighlight = ^(K93Highlight *hl) {
        [[K93Database sharedDatabase] deleteHighlightWithId:hl.highlightId];
        [weakSelf reloadHighlightsAndOverlays];
    };
    tocVC.searchHandler = ^NSArray<K93SearchResult *> *(NSString *query) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return @[];
        return [s searchActiveBookUsingFTS4:query maxResults:60] ?: @[];
    };
    tocVC.onSelectSearchResult = ^(K93SearchResult *res) {
        [weakSelf jumpToPageIndex:res.pageIndex pushReturnOrigin:YES];
    };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:tocVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark - K93ReaderChromeDelegate

- (void)readerChromeDidRequestPreviousPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.currentPageIndex > 0) {
        [self goToPageIndex:self.currentPageIndex - 1];
    } else {
        [self.chrome showToastMessage:@"Beginning of book"];
    }
}

- (void)readerChromeDidRequestNextPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.paginator && self.currentPageIndex + 1 < self.paginator.totalPageCount) {
        [self goToPageIndex:self.currentPageIndex + 1];
    } else {
        [self.chrome showToastMessage:@"End of book"];
    }
}

- (void)readerChrome:(K93ReaderChrome *)chrome didScrubToPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    [self goToPageIndex:pageIndex];
}

- (nullable NSString *)readerChrome:(K93ReaderChrome *)chrome previewSubtitleForPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    if (!self.paginator || pageIndex < 0 || pageIndex >= self.paginator.totalPageCount) return nil;
    K93PageSlice *slice = [self.paginator pageSliceAtIndex:pageIndex];
    return slice.chapterTitle;
}

- (void)readerChrome:(K93ReaderChrome *)chrome didSelectThemeMode:(K93ThemeMode)themeMode {
    (void)chrome;
    [self applyInstantThemeSwitch:themeMode];
}

- (void)readerChromeDidRequestGoToPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert =
        [K93ReaderChrome goToPageAlertWithCurrentPage:self.currentPageIndex
                                           totalPages:self.paginator.totalPageCount
                                            onConfirm:^(NSInteger pageIndex) {
            [weakSelf jumpToPageIndex:pageIndex pushReturnOrigin:YES];
        }];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didToggleHUD:(BOOL)visible {
    (void)chrome;
    if (visible) {
        [self clearActiveSelectionAnimated:NO];
    }
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didChangeFooterDisplayMode:(K93FooterDisplayMode)mode {
    (void)chrome;
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)mode forKey:kK93TextFooterDisplayModeKey];
}

- (void)readerChromeDidTapBack:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self clearActiveSelectionAnimated:NO];
    [[K93ReadingStatsTracker sharedTracker] endCurrentPageAndFlush:YES];
    self.openGeneration++;
    self.reflowGeneration++;
    [self.paginator cancelBackgroundPagination];
    [self purgeActiveBookFTSIfNeeded];
    [self persistProgress];
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)readerChromeDidTapBookmark:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.paginator) return;
    K93Database *db = [K93Database sharedDatabase];
    NSArray<K93Bookmark *> *bms = [db bookmarksForBookId:self.book.bookId];
    for (K93Bookmark *bm in bms) {
        if (bm.pageIndex == self.currentPageIndex) {
            [db deleteBookmarkWithId:bm.bookmarkId];
            self.chrome.currentPageBookmarked = NO;
            [self.chrome showToastMessage:@"Bookmark removed"];
            return;
        }
    }

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    K93Bookmark *bm = [[K93Bookmark alloc] init];
    bm.bookId = self.book.bookId;
    bm.pageIndex = self.currentPageIndex;
    bm.chapterIndex = slice ? slice.chapterIndex : 0;
    bm.charOffset = self.anchorCharOffset;
    bm.label = slice.chapterTitle.length > 0
        ? [NSString stringWithFormat:@"%@ (p.%ld)", slice.chapterTitle, (long)(self.currentPageIndex + 1)]
        : [NSString stringWithFormat:@"Page %ld", (long)(self.currentPageIndex + 1)];
    bm.excerpt = [self.paginator excerptForPageIndex:self.currentPageIndex maxLength:90] ?: @"";
    [db addBookmark:bm];
    self.chrome.currentPageBookmarked = YES;
    [self.chrome showToastMessage:@"Bookmark added"];
}

- (void)readerChromeDidTapHighlight:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.paginator) return;
    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    if (!slice) return;
    NSString *excerpt = [self.paginator excerptForPageIndex:self.currentPageIndex maxLength:120] ?: @"";

    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Add Highlight & Note"
                                            message:excerpt
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Optional note...";
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        K93Highlight *hl = [[K93Highlight alloc] init];
        hl.bookId = s.book.bookId;
        hl.chapterIndex = slice.chapterIndex;
        hl.charOffset = (NSInteger)slice.attributedRange.location;
        hl.charLength = (NSInteger)MIN(slice.attributedRange.length, (NSUInteger)80);
        hl.pageIndex = s.currentPageIndex;
        hl.selectedText = excerpt;
        hl.note = alert.textFields[0].text ?: @"";
        K93Theme *activeTheme = [K93Theme themeForMode:s.settings.themeMode];
        hl.colorHex = activeTheme.highlightColorHexes.firstObject ?: @"#F5E18C";
        [[K93Database sharedDatabase] addHighlight:hl];
        [s reloadHighlightsAndOverlays];
        [s.chrome showToastMessage:@"Highlight saved"];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)readerChromeDidTapTOC:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self presentNavigationDrawerAtSegment:0];
}

- (void)readerChromeDidTapSearch:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self presentNavigationDrawerAtSegment:3];
}

- (void)presentDictionaryLookupForWord:(nullable NSString *)word {
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdDictionary]) {
        [self.chrome showToastMessage:@"Dictionary module is disabled"];
        return;
    }
    [K93DictionaryViewController presentFromViewController:self
                                               initialWord:word
                                                 themeMode:self.settings.themeMode];
}

- (void)readerChromeDidTapDictionary:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self presentDictionaryLookupForWord:nil];
}

- (void)readerChromeDidTapAudio:(K93ReaderChrome *)chrome {
    (void)chrome;
    int64_t audioId = (self.book.bookId > 0)
        ? [[K93Database sharedDatabase] pairedAudioBookIdForBookId:self.book.bookId]
        : 0;
    if (audioId <= 0) {
        self.chrome.showAudioButton = NO;
        [self.chrome showToastMessage:@"No paired audiobook"];
        return;
    }
    K93Book *audioBook = [[K93Database sharedDatabase] bookForId:audioId];
    if (!audioBook || !K93BookFormatIsAudiobook(audioBook.format)) {
        self.chrome.showAudioButton = NO;
        [self.chrome showToastMessage:@"Paired audiobook unavailable"];
        return;
    }
    [self clearActiveSelectionAnimated:NO];
    UINavigationController *nav = [K93AudioPlayerViewController modalSheetNavigationControllerForBook:audioBook];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)readerChromeDidTapSettings:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self clearActiveSelectionAnimated:NO];
    K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:self.settings
                                                                    mode:K93SettingsPanelModeText];
    panel.showProgressBar = self.chrome.showProgressBar;
    panel.rememberPerBook = self.settings.rememberPerBook;
    panel.tapProfile = self.chrome.tapProfile;
    __weak typeof(self) weakSelf = self;
    panel.onProgressBarChanged = ^(BOOL showProgressBar) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.chrome.showProgressBar = showProgressBar;
        [[NSUserDefaults standardUserDefaults] setBool:showProgressBar forKey:kK93TextShowProgressBarKey];
    };
    panel.onTapProfileChanged = ^(K93TapProfile profile) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.chrome.tapProfile = profile;
    };
    panel.onRememberPerBookChanged = ^(BOOL rememberPerBook) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.settings.rememberPerBook = rememberPerBook;
        [s persistCurrentSettings:s.settings];
    };
    panel.onSettingsChanged = ^(K93BookSettings *updated) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;

        BOOL fontChanged = ![s.settings.fontFamily isEqualToString:updated.fontFamily];
        BOOL needsReflow = (fontChanged ||
                            fabs(s.settings.fontSize - updated.fontSize) > 0.01 ||
                            fabs(s.settings.lineHeight - updated.lineHeight) > 0.005 ||
                            fabs(s.settings.marginHorizontal - updated.marginHorizontal) > 0.5 ||
                            fabs(s.settings.marginVertical - updated.marginVertical) > 0.5 ||
                            s.settings.textAlignment != updated.textAlignment ||
                            s.settings.columnMode != updated.columnMode ||
                            s.settings.hyphenationEnabled != updated.hyphenationEnabled ||
                            s.settings.overridePublisherStyles != updated.overridePublisherStyles ||
                            fabs(s.settings.paragraphSpacing - updated.paragraphSpacing) > 0.005 ||
                            fabs(s.settings.firstLineIndent - updated.firstLineIndent) > 0.5 ||
                            s.settings.showFooter != updated.showFooter);
        BOOL themeChanged = (s.settings.themeMode != updated.themeMode);

        s.settings = updated;
        if (fontChanged) {
            [K93FontManager activateCustomFontFamily:updated.fontFamily error:NULL];
        }
        s.chrome.footerVisible = updated.showFooter;
        [s persistCurrentSettings:updated];

        if (themeChanged) {
            [s applyThemeColors];
        }
        if (needsReflow) {
            [s.view setNeedsLayout];
            [s.view layoutIfNeeded];
            s.lastViewportSize = s.pageView.bounds.size;
            [s reflowPreservingPosition];
        } else if (themeChanged && s.paginator && s.documentLoaded) {
            K93TextLayoutConfig *cfg = [s buildLayoutConfigForViewport:s.pageView.bounds.size];
            [s.paginator updateThemeConfig:cfg];
            [s.pageView invalidateFrameCache];
            [s.pageView setNeedsDisplay];
            [s.pageView updateOverlayLayers];
        }
    };
    [panel presentAsPopoverFromViewController:self
                                   sourceView:self.view
                                   sourceRect:[self.chrome settingsButtonRectInHostView]];
}

- (void)readerChromeDidTapSync:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93KoSyncClient *sync = [K93KoSyncClient sharedClient];
    if (!sync.isConfigured) {
        [self.chrome showToastMessage:@"Configure Sync in Library"];
        return;
    }

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"KOReader Sync"
                                                                   message:sync.serverURL
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Push Progress" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator || s.paginator.totalPageCount <= 0) return;
        double pct = (double)(s.currentPageIndex + 1) / (double)s.paginator.totalPageCount;
        NSString *progStr = [NSString stringWithFormat:@"%ld", (long)s.anchorCharOffset];
        [sync pushProgressForFileAtPath:s.book.filePath
                         progressString:progStr
                             percentage:pct
                             completion:^(BOOL ok, NSError * _Nullable err) {
            [s.chrome showToastMessage:(ok ? @"Sync pushed" : (err.localizedDescription ?: @"Sync failed"))];
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Pull Progress" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator || s.paginator.totalPageCount <= 0) return;
        [sync pullProgressForFileAtPath:s.book.filePath completion:^(K93KoSyncProgress * _Nullable remote, NSError * _Nullable err) {
            if (err || !remote) {
                [s.chrome showToastMessage:(err.localizedDescription ?: @"No remote progress")];
                return;
            }
            NSInteger target = (NSInteger)llround(remote.percentage * (double)(s.paginator.totalPageCount - 1));
            [s jumpToPageIndex:target pushReturnOrigin:YES];
            [s.chrome showToastMessage:[NSString stringWithFormat:@"Pulled %.0f%% (%@)",
                                        remote.percentage * 100.0, remote.deviceName]];
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.backgroundColor = [K93Theme themeForMode:self.settings.themeMode].elevatedColor;
    sheet.popoverPresentationController.sourceView = self.chrome.topBar;
    sheet.popoverPresentationController.sourceRect = self.chrome.syncButton
        ? self.chrome.syncButton.frame
        : CGRectMake(CGRectGetWidth(self.view.bounds) - 104.0, 44.0, 44.0, 20.0);
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
