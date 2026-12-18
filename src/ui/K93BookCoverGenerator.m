#import "K93BookCoverGenerator.h"
#import "../core/K93MemoryCoordinator.h"
#import <math.h>

typedef struct {
    CGFloat r;
    CGFloat g;
    CGFloat b;
} K93RGB;

static K93RGB k93_coverPaletteForFormat(K93BookFormat format) {
    switch (format) {
        case K93BookFormatEPUB: return (K93RGB){ 0.14, 0.34, 0.56 }; /* Editorial Navy */
        case K93BookFormatPDF:  return (K93RGB){ 0.62, 0.18, 0.19 }; /* Crimson Cloth */
        case K93BookFormatDjVu: return (K93RGB){ 0.09, 0.42, 0.46 }; /* Deep Teal */
        case K93BookFormatFB2:  return (K93RGB){ 0.68, 0.38, 0.12 }; /* Warm Ochre */
        case K93BookFormatMOBI: return (K93RGB){ 0.24, 0.25, 0.56 }; /* Indigo Bind */
        case K93BookFormatRTF:  return (K93RGB){ 0.46, 0.28, 0.19 }; /* Chestnut Leather */
        case K93BookFormatHTML: return (K93RGB){ 0.68, 0.26, 0.22 }; /* Terracotta */
        case K93BookFormatDOCX: return (K93RGB){ 0.15, 0.31, 0.54 }; /* Royal Slate */
        case K93BookFormatCBZ:  return (K93RGB){ 0.45, 0.22, 0.56 }; /* Deep Plum */
        case K93BookFormatMD:   return (K93RGB){ 0.15, 0.45, 0.34 }; /* Forest Green */
        case K93BookFormatTXT:  return (K93RGB){ 0.32, 0.36, 0.41 }; /* Charcoal Linen */
        case K93BookFormatM4B:  return (K93RGB){ 0.56, 0.24, 0.14 }; /* Studio Copper */
        case K93BookFormatMP3:  return (K93RGB){ 0.50, 0.28, 0.16 }; /* Warm Bronze */
        default:                return (K93RGB){ 0.34, 0.36, 0.40 };
    }
}

static CGFloat k93_clamp01(CGFloat v) {
    if (v < 0.0) return 0.0;
    if (v > 1.0) return 1.0;
    return v;
}

static NSUInteger k93_stableHash(NSString *str) {
    NSUInteger h = 5381;
    NSUInteger len = str.length;
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [str characterAtIndex:i];
        h = ((h << 5) + h) ^ (NSUInteger)c;
    }
    return h;
}

static const NSUInteger kK93CoverLRUMaxItems = 16;
static const NSUInteger kK93CoverLRUMaxBytes = 2800000; /* Strict <= 2.8 MB RAM cap for iPad 2 */

@interface K93BookCoverGenerator ()
@property (nonatomic, strong) NSLock *cacheLock;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIImage *> *lruImages;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *lruCosts;
@property (nonatomic, strong) NSMutableArray<NSString *> *lruOrder; /* 0 = LRU, last = MRU */
@property (nonatomic, assign) NSUInteger currentBytes;
@property (nonatomic, assign) CGFloat screenScale;
@end

@implementation K93BookCoverGenerator

+ (instancetype)sharedGenerator {
    static K93BookCoverGenerator *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93BookCoverGenerator alloc] init];
    });
    return shared;
}

+ (UIColor *)badgeColorForFormat:(K93BookFormat)format {
    switch (format) {
        case K93BookFormatEPUB: return [UIColor colorWithRed:0.16 green:0.44 blue:0.74 alpha:1.0];
        case K93BookFormatPDF:  return [UIColor colorWithRed:0.76 green:0.22 blue:0.22 alpha:1.0];
        case K93BookFormatDjVu: return [UIColor colorWithRed:0.08 green:0.52 blue:0.56 alpha:1.0];
        case K93BookFormatFB2:  return [UIColor colorWithRed:0.78 green:0.44 blue:0.12 alpha:1.0];
        case K93BookFormatMOBI: return [UIColor colorWithRed:0.29 green:0.31 blue:0.70 alpha:1.0];
        case K93BookFormatRTF:  return [UIColor colorWithRed:0.56 green:0.33 blue:0.20 alpha:1.0];
        case K93BookFormatHTML: return [UIColor colorWithRed:0.80 green:0.31 blue:0.24 alpha:1.0];
        case K93BookFormatDOCX: return [UIColor colorWithRed:0.16 green:0.38 blue:0.68 alpha:1.0];
        case K93BookFormatCBZ:  return [UIColor colorWithRed:0.55 green:0.27 blue:0.70 alpha:1.0];
        case K93BookFormatMD:   return [UIColor colorWithRed:0.16 green:0.54 blue:0.39 alpha:1.0];
        case K93BookFormatTXT:  return [UIColor colorWithRed:0.42 green:0.45 blue:0.50 alpha:1.0];
        case K93BookFormatM4B:  return [UIColor colorWithRed:0.74 green:0.31 blue:0.18 alpha:1.0];
        case K93BookFormatMP3:  return [UIColor colorWithRed:0.66 green:0.36 blue:0.18 alpha:1.0];
        default:                return [UIColor colorWithRed:0.42 green:0.44 blue:0.48 alpha:1.0];
    }
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _cacheLock = [[NSLock alloc] init];
        _lruImages = [NSMutableDictionary dictionaryWithCapacity:kK93CoverLRUMaxItems];
        _lruCosts = [NSMutableDictionary dictionaryWithCapacity:kK93CoverLRUMaxItems];
        _lruOrder = [NSMutableArray arrayWithCapacity:kK93CoverLRUMaxItems];
        _currentBytes = 0;
        CGFloat s = [UIScreen mainScreen].scale;
        _screenScale = (s >= 1.0 && s <= 2.0) ? s : 1.0;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleMemoryWarning:)
                                                     name:UIApplicationDidReceiveMemoryWarningNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleMemoryTierNotification:)
                                                     name:K93MemoryCoordinatorDidTriggerTierNotification
                                                   object:nil];
    }
    return self;
}

- (void)handleMemoryTierNotification:(NSNotification *)note {
    NSNumber *tierNum = note.userInfo[K93MemoryCoordinatorTierKey];
    NSNumber *trimOnly = note.userInfo[K93MemoryCoordinatorTrimCoversOnlyKey];
    if ([tierNum integerValue] >= K93MemoryTier2 || ![trimOnly boolValue]) {
        [self clearCache];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSUInteger)maxCacheItems {
    return kK93CoverLRUMaxItems;
}

- (NSUInteger)maxCacheBytes {
    return kK93CoverLRUMaxBytes;
}

- (NSUInteger)cachedItemCount {
    [self.cacheLock lock];
    NSUInteger count = self.lruOrder.count;
    [self.cacheLock unlock];
    return count;
}

- (NSUInteger)cachedByteCount {
    [self.cacheLock lock];
    NSUInteger bytes = self.currentBytes;
    [self.cacheLock unlock];
    return bytes;
}

- (void)handleMemoryWarning:(NSNotification *)note {
    (void)note;
    [self clearCache];
}

- (void)evictCoverForBook:(K93Book *)book {
    if (!book) return;
    NSString *prefix = [NSString stringWithFormat:@"%ld|", (long)book.format];
    NSString *title = book.title.length > 0 ? book.title : (book.fileName ?: @"");
    NSString *author = book.author ?: @"";
    NSString *suffix = [NSString stringWithFormat:@"|%@|%@", title, author];
    NSString *altSuffix = (book.fileName.length > 0)
        ? [NSString stringWithFormat:@"|%@|%@", book.fileName, author]
        : nil;

    [self.cacheLock lock];
    NSMutableArray<NSString *> *toRemove = [NSMutableArray array];
    for (NSString *key in self.lruOrder) {
        if ([key hasPrefix:prefix] &&
            ([key hasSuffix:suffix] || (altSuffix != nil && [key hasSuffix:altSuffix]))) {
            [toRemove addObject:key];
        }
    }
    for (NSString *key in toRemove) {
        NSUInteger oldCost = [self.lruCosts[key] unsignedIntegerValue];
        self.currentBytes = (self.currentBytes >= oldCost) ? (self.currentBytes - oldCost) : 0;
        [self.lruImages removeObjectForKey:key];
        [self.lruCosts removeObjectForKey:key];
        [self.lruOrder removeObject:key];
    }
    [self.cacheLock unlock];
}

- (void)clearCache {
    [self.cacheLock lock];
    [self.lruImages removeAllObjects];
    [self.lruCosts removeAllObjects];
    [self.lruOrder removeAllObjects];
    self.currentBytes = 0;
    [self.cacheLock unlock];
}

- (nullable UIImage *)lruObjectForKey:(NSString *)key {
    if (key.length == 0) return nil;
    [self.cacheLock lock];
    UIImage *img = self.lruImages[key];
    if (img) {
        NSUInteger idx = [self.lruOrder indexOfObject:key];
        if (idx != NSNotFound && idx + 1 < self.lruOrder.count) {
            [self.lruOrder removeObjectAtIndex:idx];
            [self.lruOrder addObject:key];
        }
    }
    [self.cacheLock unlock];
    return img;
}

- (void)lruSetObject:(UIImage *)image forKey:(NSString *)key cost:(NSUInteger)cost {
    if (!image || key.length == 0) return;
    [self.cacheLock lock];

    NSNumber *existingCost = self.lruCosts[key];
    if (existingCost) {
        NSUInteger oldCost = [existingCost unsignedIntegerValue];
        self.currentBytes = (self.currentBytes >= oldCost) ? (self.currentBytes - oldCost) : 0;
        [self.lruImages removeObjectForKey:key];
        [self.lruCosts removeObjectForKey:key];
        [self.lruOrder removeObject:key];
    }

    if (cost <= kK93CoverLRUMaxBytes) {
        while (self.lruOrder.count > 0 &&
               (self.lruOrder.count >= kK93CoverLRUMaxItems ||
                self.currentBytes + cost > kK93CoverLRUMaxBytes)) {
            NSString *evictKey = self.lruOrder[0];
            NSUInteger evictCost = [self.lruCosts[evictKey] unsignedIntegerValue];
            self.currentBytes = (self.currentBytes >= evictCost) ? (self.currentBytes - evictCost) : 0;
            [self.lruImages removeObjectForKey:evictKey];
            [self.lruCosts removeObjectForKey:evictKey];
            [self.lruOrder removeObjectAtIndex:0];
        }

        self.lruImages[key] = image;
        self.lruCosts[key] = @(cost);
        [self.lruOrder addObject:key];
        self.currentBytes += cost;
    }

    [self.cacheLock unlock];
}

- (NSString *)cacheKeyForBook:(K93Book *)book size:(CGSize)size {
    NSInteger w = MAX(32, (NSInteger)llround(size.width));
    NSInteger h = MAX(48, (NSInteger)llround(size.height));
    NSString *title = book.title.length > 0 ? book.title : (book.fileName ?: @"");
    NSString *author = book.author ?: @"";
    return [NSString stringWithFormat:@"%ld|%ldx%ld|%@|%@",
            (long)book.format, (long)w, (long)h, title, author];
}

- (nullable UIImage *)cachedCoverImageForBook:(K93Book *)book size:(CGSize)size {
    if (!book) return nil;
    NSString *key = [self cacheKeyForBook:book size:size];
    return [self lruObjectForKey:key];
}

- (UIImage *)coverImageForBook:(K93Book *)book size:(CGSize)size {
    CGFloat w = MAX(36.0, round(size.width));
    CGFloat h = MAX(54.0, round(size.height));
    CGSize normSize = CGSizeMake(w, h);

    NSString *key = [self cacheKeyForBook:book size:normSize];
    UIImage *cached = [self lruObjectForKey:key];
    if (cached) {
        return cached;
    }

    NSString *displayTitle = book.title.length > 0 ? book.title : (book.fileName ?: @"Untitled");
    NSString *displayAuthor = book.author ?: @"";
    BOOL isAudio = K93BookFormatIsAudiobook(book.format);
    NSString *formatLabel = isAudio
        ? [NSString stringWithFormat:@"AUDIO / %@", K93BookFormatBadgeTitle(book.format)]
        : K93BookFormatBadgeTitle(book.format);

    /* Subtle deterministic tonal shift so neighboring books of same format stay distinct */
    K93RGB base = k93_coverPaletteForFormat(book.format);
    NSUInteger hash = k93_stableHash(displayTitle);
    CGFloat delta = ((CGFloat)(hash % 11) - 5.0) * 0.014;
    CGFloat r = k93_clamp01(base.r + delta);
    CGFloat g = k93_clamp01(base.g + delta * 0.8);
    CGFloat b = k93_clamp01(base.b - delta * 0.6);

    UIColor *topColor = [UIColor colorWithRed:k93_clamp01(r + 0.07)
                                        green:k93_clamp01(g + 0.07)
                                         blue:k93_clamp01(b + 0.07)
                                        alpha:1.0];
    UIColor *bottomColor = [UIColor colorWithRed:k93_clamp01(r - 0.08)
                                           green:k93_clamp01(g - 0.08)
                                            blue:k93_clamp01(b - 0.08)
                                           alpha:1.0];
    UIColor *spineColor = [UIColor colorWithRed:k93_clamp01(r - 0.14)
                                          green:k93_clamp01(g - 0.14)
                                           blue:k93_clamp01(b - 0.14)
                                          alpha:1.0];

    CGFloat scale = self.screenScale;
    if (scale < 1.0) scale = 1.0;
    if (scale > 2.0) scale = 2.0;

    UIGraphicsBeginImageContextWithOptions(normSize, YES, scale);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) {
        UIGraphicsEndImageContext();
        return [[UIImage alloc] init];
    }

    /* 1. Rich clothbound vertical gradient */
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    NSArray *gradColors = @[ (__bridge id)topColor.CGColor, (__bridge id)bottomColor.CGColor ];
    CGFloat locs[2] = { 0.0, 1.0 };
    CGGradientRef gradient = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)gradColors, locs);
    CGContextDrawLinearGradient(ctx,
                                gradient,
                                CGPointMake(0.0, 0.0),
                                CGPointMake(w * 0.25, h),
                                0);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(cs);

    /* 2. Left book-spine stripe + subtle embossed hinge crease */
    CGFloat spineW = MAX(5.0, floor(w * 0.11));
    [spineColor setFill];
    CGContextFillRect(ctx, CGRectMake(0.0, 0.0, spineW, h));

    /* Dark hinge groove */
    [[UIColor colorWithWhite:0.0 alpha:0.24] setFill];
    CGContextFillRect(ctx, CGRectMake(spineW, 0.0, 1.0, h));

    /* Soft paper highlight next to hinge */
    [[UIColor colorWithWhite:1.0 alpha:0.14] setFill];
    CGContextFillRect(ctx, CGRectMake(spineW + 1.0, 0.0, 1.0, h));

    /* Subtle right page-edge sheen */
    [[UIColor colorWithWhite:1.0 alpha:0.08] setFill];
    CGContextFillRect(ctx, CGRectMake(w - 1.5, 0.0, 1.5, h));

    /* 3. Typographic layout scaled cleanly for both list thumbs and grid cards */
    BOOL compact = (w < 72.0);
    CGFloat leftPad = spineW + (compact ? 4.0 : MAX(8.0, floor(w * 0.075)));
    CGFloat rightPad = compact ? 4.0 : MAX(8.0, floor(w * 0.075));
    CGFloat textW = MAX(18.0, w - leftPad - rightPad);

    if (compact) {
        /* Clean mini-cover for list thumbnails: format tag + short title */
        NSMutableParagraphStyle *pStyle = [[NSMutableParagraphStyle alloc] init];
        pStyle.alignment = NSTextAlignmentLeft;
        pStyle.lineBreakMode = NSLineBreakByTruncatingTail;

        UIFont *fmtFont = [UIFont boldSystemFontOfSize:MAX(7.0, floor(w * 0.17))];
        NSDictionary *fmtAttrs = @{
            NSFontAttributeName: fmtFont,
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.85],
            NSParagraphStyleAttributeName: pStyle
        };
        [formatLabel drawInRect:CGRectMake(leftPad, floor(h * 0.12), textW, fmtFont.lineHeight + 2.0)
                 withAttributes:fmtAttrs];

        [[UIColor colorWithWhite:1.0 alpha:0.32] setFill];
        CGContextFillRect(ctx, CGRectMake(leftPad, floor(h * 0.34), textW * 0.65, 1.0));

        UIFont *miniTitleFont = [UIFont fontWithName:@"Georgia-Bold" size:MAX(7.5, floor(w * 0.17))]
                             ?: [UIFont boldSystemFontOfSize:MAX(7.5, floor(w * 0.17))];
        NSMutableParagraphStyle *tStyle = [[NSMutableParagraphStyle alloc] init];
        tStyle.alignment = NSTextAlignmentLeft;
        tStyle.lineBreakMode = NSLineBreakByTruncatingTail;
        NSDictionary *tAttrs = @{
            NSFontAttributeName: miniTitleFont,
            NSForegroundColorAttributeName: [UIColor colorWithWhite:0.98 alpha:0.95],
            NSParagraphStyleAttributeName: tStyle
        };
        [displayTitle drawWithRect:CGRectMake(leftPad, floor(h * 0.42), textW, floor(h * 0.48))
                           options:(NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine)
                        attributes:tAttrs
                           context:nil];
    } else {
        /* Full editorial clothbound cover for grid cards & Continue Reading hero */
        CGFloat topY = floor(h * 0.085);

        /* Subtle inset framing border on the cover face */
        CGFloat frameInset = MAX(5.0, floor(w * 0.04));
        CGRect borderRect = CGRectMake(spineW + frameInset,
                                       frameInset,
                                       w - spineW - frameInset * 2.0,
                                       h - frameInset * 2.0);
        [[UIColor colorWithWhite:1.0 alpha:0.14] setStroke];
        UIBezierPath *framePath = [UIBezierPath bezierPathWithRoundedRect:borderRect cornerRadius:2.0];
        framePath.lineWidth = 0.75;
        [framePath stroke];

        /* Top format label with subtle rule */
        CGFloat fmtSize = MAX(8.5, MIN(11.0, floor(w * 0.068)));
        UIFont *fmtFont = [UIFont fontWithName:@"HelveticaNeue-Medium" size:fmtSize]
                       ?: [UIFont boldSystemFontOfSize:fmtSize];
        NSDictionary *fmtAttrs = @{
            NSFontAttributeName: fmtFont,
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.78],
            NSKernAttributeName: @(1.2)
        };
        [formatLabel drawAtPoint:CGPointMake(leftPad, topY) withAttributes:fmtAttrs];

        CGFloat ruleY = topY + fmtFont.lineHeight + 5.0;
        [[UIColor colorWithWhite:1.0 alpha:0.30] setFill];
        CGContextFillRect(ctx, CGRectMake(leftPad, ruleY, MIN(textW, 28.0), 1.5));

        /* Subtle headphone/waveform badge on audiobook fallback covers */
        if (isAudio) {
            CGFloat emblemR = MAX(8.0, MIN(14.0, floor(w * 0.085)));
            CGFloat cx = w - rightPad - emblemR - 2.0;
            CGFloat cy = topY + emblemR * 0.85;
            CGContextSaveGState(ctx);
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.42].CGColor);
            CGContextSetLineWidth(ctx, MAX(1.3, emblemR * 0.16));
            CGContextSetLineCap(ctx, kCGLineCapRound);
            CGContextAddArc(ctx, cx, cy, emblemR * 0.72, (CGFloat)M_PI, 0.0f, 0);
            CGContextStrokePath(ctx);
            /* Ear cups */
            CGFloat cupW = MAX(2.5, emblemR * 0.28);
            CGFloat cupH = MAX(5.0, emblemR * 0.56);
            [[UIColor colorWithWhite:1.0 alpha:0.42] setFill];
            CGContextFillRect(ctx, CGRectMake(cx - emblemR * 0.72 - cupW * 0.5, cy, cupW, cupH));
            CGContextFillRect(ctx, CGRectMake(cx + emblemR * 0.72 - cupW * 0.5, cy, cupW, cupH));
            CGContextRestoreGState(ctx);
        }

        /* Typeset book title (adaptive font size based on length & cover width) */
        CGFloat baseTitleSize = floor(w * 0.118);
        if (displayTitle.length > 48) {
            baseTitleSize *= 0.76;
        } else if (displayTitle.length > 26) {
            baseTitleSize *= 0.88;
        }
        baseTitleSize = MAX(10.5, MIN(22.0, baseTitleSize));
        UIFont *titleFont = [UIFont fontWithName:@"Georgia-Bold" size:baseTitleSize]
                         ?: [UIFont boldSystemFontOfSize:baseTitleSize];

        NSMutableParagraphStyle *titlePara = [[NSMutableParagraphStyle alloc] init];
        titlePara.alignment = NSTextAlignmentLeft;
        titlePara.lineBreakMode = NSLineBreakByWordWrapping;
        titlePara.lineSpacing = 1.5;

        NSDictionary *titleAttrs = @{
            NSFontAttributeName: titleFont,
            NSForegroundColorAttributeName: [UIColor colorWithRed:0.99 green:0.98 blue:0.95 alpha:0.98],
            NSParagraphStyleAttributeName: titlePara
        };

        CGFloat titleY = ruleY + MAX(10.0, floor(h * 0.065));
        CGFloat authorReserve = (displayAuthor.length > 0) ? MAX(28.0, floor(h * 0.22)) : floor(h * 0.12);
        CGFloat titleH = MAX(24.0, h - titleY - authorReserve);
        [displayTitle drawWithRect:CGRectMake(leftPad, titleY, textW, titleH)
                           options:(NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine)
                        attributes:titleAttrs
                           context:nil];

        /* Bottom hairline + Author credit (or audiobook duration fallback) */
        NSString *footerText = displayAuthor;
        if (isAudio && book.durationSeconds > 1.0) {
            NSString *dur = K93FormatDurationSeconds(book.durationSeconds);
            footerText = (displayAuthor.length > 0)
                ? [NSString stringWithFormat:@"%@ (%@)", displayAuthor, dur]
                : [NSString stringWithFormat:@"Duration %@", dur];
        }
        if (footerText.length > 0) {
            CGFloat authorFontSize = MAX(9.0, MIN(13.0, floor(w * 0.078)));
            UIFont *authorFont = [UIFont fontWithName:@"Georgia-Italic" size:authorFontSize]
                              ?: [UIFont italicSystemFontOfSize:authorFontSize];
            NSMutableParagraphStyle *authorPara = [[NSMutableParagraphStyle alloc] init];
            authorPara.alignment = NSTextAlignmentLeft;
            authorPara.lineBreakMode = NSLineBreakByTruncatingTail;

            NSDictionary *authorAttrs = @{
                NSFontAttributeName: authorFont,
                NSForegroundColorAttributeName: [UIColor colorWithRed:0.96 green:0.95 blue:0.92 alpha:0.84],
                NSParagraphStyleAttributeName: authorPara
            };

            CGFloat bottomRuleY = h - MAX(26.0, floor(h * 0.175));
            [[UIColor colorWithWhite:1.0 alpha:0.24] setFill];
            CGContextFillRect(ctx, CGRectMake(leftPad, bottomRuleY, textW * 0.45, 0.75));

            CGFloat authorY = bottomRuleY + 5.0;
            CGFloat authorH = MAX(14.0, h - authorY - floor(h * 0.055));
            [footerText drawWithRect:CGRectMake(leftPad, authorY, textW, authorH)
                             options:(NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine)
                          attributes:authorAttrs
                             context:nil];
        }
    }

    UIImage *result = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();

    if (result) {
        NSUInteger estCost = (NSUInteger)(ceil(w * scale) * ceil(h * scale) * 4.0);
        CGImageRef cgImg = result.CGImage;
        NSUInteger cgCost = cgImg ? (NSUInteger)(CGImageGetBytesPerRow(cgImg) * CGImageGetHeight(cgImg)) : 0;
        NSUInteger cost = MAX(estCost, cgCost);
        [self lruSetObject:result forKey:key cost:cost];
    }
    return result ?: [[UIImage alloc] init];
}

@end
