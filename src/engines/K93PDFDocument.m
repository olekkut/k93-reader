#import "K93PDFDocument.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

static const NSUInteger kK93PDFMaxCachePages = 2;
static const NSUInteger kK93PDFMaxCacheBytes = 24 * 1024 * 1024; /* Strict < 25 MB peak bitmap budget */
static const CGFloat    kK93PDFMaxBitmapDim  = 2048.0;

@interface K93PDFCacheEntry : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, assign) NSUInteger byteCost;
@end

@implementation K93PDFCacheEntry
@end

@interface K93PDFDocument () {
    CGPDFDocumentRef _document;
    dispatch_queue_t _pdfQueue;
    dispatch_queue_t _cacheQueue;
    NSMutableArray<K93PDFCacheEntry *> *_lruCache;
    NSUInteger _cachedBytes;
    NSMutableDictionary<NSNumber *, NSValue *> *_perPageCropCache;
    BOOL _hasOddEvenCrop;
    CGRect _oddCropRect;
    CGRect _evenCropRect;
}
@property (nonatomic, readwrite, copy) NSString *filePath;
@property (nonatomic, readwrite) NSInteger pageCount;
@property (nonatomic, readwrite, copy) NSString *title;
@property (nonatomic, readwrite, copy) NSString *author;
@property (nonatomic, readwrite, copy) NSArray<K93TOCItem *> *tableOfContents;
@end

@implementation K93PDFDocument

- (instancetype)initWithFilePath:(NSString *)filePath {
    self = [super init];
    if (!self) return nil;

    if (filePath.length == 0) return nil;
    NSURL *url = [NSURL fileURLWithPath:filePath];
    _document = CGPDFDocumentCreateWithURL((__bridge CFURLRef)url);
    if (_document == NULL) {
        return nil;
    }

    _filePath = [filePath copy];
    _pageCount = (NSInteger)CGPDFDocumentGetNumberOfPages(_document);
    _pdfQueue = dispatch_queue_create("org.olekkut.k93reader.pdf", DISPATCH_QUEUE_SERIAL);
    _cacheQueue = dispatch_queue_create("org.olekkut.k93reader.pdf.cache", DISPATCH_QUEUE_SERIAL);
    _lruCache = [NSMutableArray arrayWithCapacity:kK93PDFMaxCachePages + 1];
    _perPageCropCache = [NSMutableDictionary dictionary];

    [self extractMetadataAndOutlines];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryWarning:)
                                                 name:UIApplicationDidReceiveMemoryWarningNotification
                                               object:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_document != NULL) {
        CGPDFDocumentRelease(_document);
        _document = NULL;
    }
}

- (void)handleMemoryWarning:(NSNotification *)note {
    (void)note;
    [self clearCache];
}

- (void)clearCache {
    dispatch_sync(_cacheQueue, ^{
        [self->_lruCache removeAllObjects];
        self->_cachedBytes = 0;
    });
}

#pragma mark - Metadata & PDF Outlines

static NSString *K93PDFStringFromDict(CGPDFDictionaryRef dict, const char *key) {
    if (dict == NULL) return @"";
    CGPDFStringRef pdfStr = NULL;
    if (!CGPDFDictionaryGetString(dict, key, &pdfStr) || pdfStr == NULL) {
        return @"";
    }
    CFStringRef cfStr = CGPDFStringCopyTextString(pdfStr);
    if (cfStr == NULL) return @"";
    NSString *result = (__bridge_transfer NSString *)cfStr;
    return [result stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

- (NSInteger)resolvePageIndexForDestArray:(CGPDFArrayRef)destArray
                              pageDictMap:(CFDictionaryRef)pageDictMap {
    if (destArray == NULL || CGPDFArrayGetCount(destArray) == 0) {
        return -1;
    }
    CGPDFDictionaryRef pageDict = NULL;
    if (CGPDFArrayGetDictionary(destArray, 0, &pageDict) && pageDict != NULL) {
        const void *val = NULL;
        if (CFDictionaryGetValueIfPresent(pageDictMap, pageDict, &val)) {
            return (NSInteger)(uintptr_t)val;
        }
    }
    CGPDFInteger pageNum = -1;
    if (CGPDFArrayGetInteger(destArray, 0, &pageNum)) {
        if (pageNum >= 0 && pageNum < self.pageCount) {
            return (NSInteger)pageNum;
        }
    }
    return -1;
}

- (NSInteger)resolvePageIndexForOutlineItem:(CGPDFDictionaryRef)item
                                pageDictMap:(CFDictionaryRef)pageDictMap {
    if (item == NULL) return -1;

    CGPDFArrayRef destArray = NULL;
    if (CGPDFDictionaryGetArray(item, "Dest", &destArray)) {
        NSInteger idx = [self resolvePageIndexForDestArray:destArray pageDictMap:pageDictMap];
        if (idx >= 0) return idx;
    }

    CGPDFDictionaryRef action = NULL;
    if (CGPDFDictionaryGetDictionary(item, "A", &action) && action != NULL) {
        CGPDFArrayRef dArray = NULL;
        if (CGPDFDictionaryGetArray(action, "D", &dArray)) {
            NSInteger idx = [self resolvePageIndexForDestArray:dArray pageDictMap:pageDictMap];
            if (idx >= 0) return idx;
        }
    }
    return -1;
}

- (NSArray<K93TOCItem *> *)parseOutlineNode:(CGPDFDictionaryRef)first
                                      level:(NSInteger)level
                                pageDictMap:(CFDictionaryRef)pageDictMap
                                  itemBudget:(NSInteger *)budget {
    if (first == NULL || level > 8 || *budget <= 0) {
        return @[];
    }

    NSMutableArray<K93TOCItem *> *items = [NSMutableArray array];
    CGPDFDictionaryRef curr = first;

    while (curr != NULL && *budget > 0) {
        (*budget)--;
        NSString *title = K93PDFStringFromDict(curr, "Title");
        NSInteger pageIdx = [self resolvePageIndexForOutlineItem:curr pageDictMap:pageDictMap];

        K93TOCItem *toc = [[K93TOCItem alloc] init];
        toc.title = title.length > 0 ? title : [NSString stringWithFormat:@"Page %ld", (long)(pageIdx >= 0 ? pageIdx + 1 : 1)];
        toc.pageIndex = pageIdx;
        toc.chapterIndex = pageIdx;
        toc.level = level;

        CGPDFDictionaryRef child = NULL;
        if (CGPDFDictionaryGetDictionary(curr, "First", &child) && child != NULL) {
            toc.children = [self parseOutlineNode:child level:level + 1 pageDictMap:pageDictMap itemBudget:budget];
        }
        [items addObject:toc];

        CGPDFDictionaryRef next = NULL;
        if (!CGPDFDictionaryGetDictionary(curr, "Next", &next) || next == curr) {
            break;
        }
        curr = next;
    }

    return items;
}

- (void)extractMetadataAndOutlines {
    CGPDFDictionaryRef info = CGPDFDocumentGetInfo(_document);
    self.title = K93PDFStringFromDict(info, "Title");
    self.author = K93PDFStringFromDict(info, "Author");

    CGPDFDictionaryRef catalog = CGPDFDocumentGetCatalog(_document);
    if (catalog == NULL) {
        self.tableOfContents = @[];
        return;
    }

    CGPDFDictionaryRef outlines = NULL;
    if (!CGPDFDictionaryGetDictionary(catalog, "Outlines", &outlines) || outlines == NULL) {
        self.tableOfContents = @[];
        return;
    }

    CGPDFDictionaryRef first = NULL;
    if (!CGPDFDictionaryGetDictionary(outlines, "First", &first) || first == NULL) {
        self.tableOfContents = @[];
        return;
    }

    /* Map page dictionary pointer -> 0-based page index */
    CFMutableDictionaryRef pageDictMap = CFDictionaryCreateMutable(kCFAllocatorDefault,
                                                                   (CFIndex)self.pageCount,
                                                                   NULL, NULL);
    for (NSInteger i = 0; i < self.pageCount; i++) {
        CGPDFPageRef page = CGPDFDocumentGetPage(_document, (size_t)(i + 1));
        if (page != NULL) {
            CGPDFDictionaryRef dict = CGPDFPageGetDictionary(page);
            if (dict != NULL) {
                CFDictionarySetValue(pageDictMap, dict, (const void *)(uintptr_t)i);
            }
        }
    }

    NSInteger budget = 1024;
    self.tableOfContents = [self parseOutlineNode:first level:0 pageDictMap:pageDictMap itemBudget:&budget];
    CFRelease(pageDictMap);
}

#pragma mark - Upright Geometry & Smart Auto-Margin-Crop

- (CGRect)uprightRectForPageLocked:(NSInteger)pageIndex {
    if (_document == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return CGRectZero;
    }
    CGPDFPageRef page = CGPDFDocumentGetPage(_document, (size_t)(pageIndex + 1));
    if (page == NULL) return CGRectZero;

    CGRect box = CGPDFPageGetBoxRect(page, kCGPDFMediaBox);
    int rot = CGPDFPageGetRotationAngle(page) % 360;
    if (rot < 0) rot += 360;
    if (rot == 90 || rot == 270) {
        return CGRectMake(0, 0, fabs(box.size.height), fabs(box.size.width));
    }
    return CGRectMake(0, 0, fabs(box.size.width), fabs(box.size.height));
}

- (CGRect)mediaBoxForPage:(NSInteger)pageIndex {
    __block CGRect rect = CGRectZero;
    dispatch_sync(_pdfQueue, ^{
        rect = [self uprightRectForPageLocked:pageIndex];
    });
    return rect;
}

- (CGRect)computeTightCropBoxForPageLocked:(NSInteger)pageIndex {
    NSNumber *key = @(pageIndex);
    NSValue *cached = _perPageCropCache[key];
    if (cached != nil) {
        return [cached CGRectValue];
    }

    CGRect fullRect = [self uprightRectForPageLocked:pageIndex];
    if (fullRect.size.width <= 1.0 || fullRect.size.height <= 1.0) {
        return fullRect;
    }

    CGPDFPageRef page = CGPDFDocumentGetPage(_document, (size_t)(pageIndex + 1));
    if (page == NULL) return fullRect;

    /* Fast ~180px wide 8-bit grayscale thumbnail scan (~45 KB RAM) */
    const NSInteger thumbW = 180;
    NSInteger thumbH = (NSInteger)round((fullRect.size.height / fullRect.size.width) * (CGFloat)thumbW);
    if (thumbH < 32) thumbH = 32;
    if (thumbH > 360) thumbH = 360;

    size_t bufSize = (size_t)(thumbW * thumbH);
    uint8_t *pixels = (uint8_t *)malloc(bufSize);
    if (pixels == NULL) return fullRect;
    memset(pixels, 255, bufSize);

    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(pixels,
                                             (size_t)thumbW,
                                             (size_t)thumbH,
                                             8,
                                             (size_t)thumbW,
                                             gray,
                                             (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(gray);

    if (ctx == NULL) {
        free(pixels);
        return fullRect;
    }

    CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
    CGRect thumbRect = CGRectMake(0, 0, (CGFloat)thumbW, (CGFloat)thumbH);
    CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, thumbRect, 0, true);
    CGContextConcatCTM(ctx, xform);
    CGContextDrawPDFPage(ctx, page);
    CGContextRelease(ctx);

    /* Find tight non-white content bounding box (ignoring 1px edge border artifacts) */
    const uint8_t threshold = 244;
    NSInteger minX = thumbW, maxX = -1;
    NSInteger minY = thumbH, maxY = -1;

    for (NSInteger y = 1; y < thumbH - 1; y++) {
        const uint8_t *row = pixels + y * thumbW;
        for (NSInteger x = 1; x < thumbW - 1; x++) {
            if (row[x] < threshold) {
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
            }
        }
    }
    free(pixels);

    CGRect result = fullRect;
    if (maxX > minX && maxY > minY) {
        /* Convert top-down bitmap rows into upright PDF bottom-left coordinates */
        CGFloat x0 = ((CGFloat)minX / (CGFloat)thumbW) * fullRect.size.width;
        CGFloat x1 = ((CGFloat)(maxX + 1) / (CGFloat)thumbW) * fullRect.size.width;
        CGFloat yBottom = ((CGFloat)(thumbH - 1 - maxY) / (CGFloat)thumbH) * fullRect.size.height;
        CGFloat yTop = ((CGFloat)(thumbH - minY) / (CGFloat)thumbH) * fullRect.size.height;

        /* Add small 2% breathing margin so glyph edges/rules never touch screen edge */
        CGFloat padX = fullRect.size.width * 0.02;
        CGFloat padY = fullRect.size.height * 0.02;

        x0 = fmax(0.0, x0 - padX);
        x1 = fmin(fullRect.size.width, x1 + padX);
        yBottom = fmax(0.0, yBottom - padY);
        yTop = fmin(fullRect.size.height, yTop + padY);

        CGFloat cw = x1 - x0;
        CGFloat ch = yTop - yBottom;

        /* Guard against degenerate tiny crops (e.g. page number only) */
        if (cw >= fullRect.size.width * 0.15 && ch >= fullRect.size.height * 0.10) {
            result = CGRectMake(x0, yBottom, cw, ch);
        }
    }

    /* Cap crop cache dictionary size */
    if (_perPageCropCache.count > 256) {
        [_perPageCropCache removeAllObjects];
    }
    _perPageCropCache[key] = [NSValue valueWithCGRect:result];
    return result;
}

- (void)ensureOddEvenCropLocked {
    if (_hasOddEvenCrop || _pageCount <= 0) return;

    CGRect oddUnion = CGRectNull;
    CGRect evenUnion = CGRectNull;

    NSInteger step = MAX(1, _pageCount / 12);
    NSInteger sampledOdd = 0, sampledEven = 0;

    for (NSInteger i = 0; i < _pageCount && (sampledOdd < 6 || sampledEven < 6); i += step) {
        if ((i % 2) == 0 && sampledEven < 6) {
            CGRect r = [self computeTightCropBoxForPageLocked:i];
            evenUnion = CGRectIsNull(evenUnion) ? r : CGRectUnion(evenUnion, r);
            sampledEven++;
        } else if ((i % 2) == 1 && sampledOdd < 6) {
            CGRect r = [self computeTightCropBoxForPageLocked:i];
            oddUnion = CGRectIsNull(oddUnion) ? r : CGRectUnion(oddUnion, r);
            sampledOdd++;
        }
    }

    if (CGRectIsNull(evenUnion) && _pageCount > 0) {
        evenUnion = [self computeTightCropBoxForPageLocked:0];
    }
    if (CGRectIsNull(oddUnion)) {
        oddUnion = (_pageCount > 1) ? [self computeTightCropBoxForPageLocked:1] : evenUnion;
    }

    _evenCropRect = evenUnion;
    _oddCropRect = oddUnion;
    _hasOddEvenCrop = YES;
}

- (CGRect)autoCropBoxForPageLocked:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode {
    CGRect fullRect = [self uprightRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullRect)) return CGRectZero;

    if (cropMode == K93PDFCropModeAutoCrop) {
        return [self computeTightCropBoxForPageLocked:pageIndex];
    } else if (cropMode == K93PDFCropModeAutoCropOddEven) {
        [self ensureOddEvenCropLocked];
        CGRect parityRect = ((pageIndex % 2) == 0) ? _evenCropRect : _oddCropRect;
        CGRect clipped = CGRectIntersection(parityRect, fullRect);
        return CGRectIsEmpty(clipped) ? fullRect : clipped;
    }
    return fullRect;
}

- (CGRect)autoCropBoxForPage:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode {
    __block CGRect result = CGRectZero;
    dispatch_sync(_pdfQueue, ^{
        result = [self autoCropBoxForPageLocked:pageIndex mode:cropMode];
    });
    return result;
}

#pragma mark - Fast Theme Pixel Filters (Night / Sepia / E-Ink)

static void K93ApplyThemeLUT(uint8_t *rgba, size_t pixelCount, K93ThemeMode theme) {
    if (theme == K93ThemeModeDay) {
        return;
    }
    if (theme == K93ThemeModeNight) {
        /* Warm dark-mode invert LUT: white(255)->#1A1A1E, black(0)->#DCDCD8 */
        uint8_t lutR[256], lutG[256], lutB[256];
        for (int i = 0; i < 256; i++) {
            int inv = 255 - i;
            lutR[i] = (uint8_t)(26 + ((inv * 194) >> 8));
            lutG[i] = (uint8_t)(26 + ((inv * 194) >> 8));
            lutB[i] = (uint8_t)(30 + ((inv * 188) >> 8));
        }
        uint8_t *p = rgba;
        for (size_t i = 0; i < pixelCount; i++, p += 4) {
            p[0] = lutR[p[0]];
            p[1] = lutG[p[1]];
            p[2] = lutB[p[2]];
        }
    } else if (theme == K93ThemeModeSepia) {
        /* Warm paper tint LUT */
        uint8_t lutR[256], lutG[256], lutB[256];
        for (int i = 0; i < 256; i++) {
            lutR[i] = (uint8_t)((i * 246) >> 8);
            lutG[i] = (uint8_t)((i * 234) >> 8);
            lutB[i] = (uint8_t)((i * 206) >> 8);
        }
        uint8_t *p = rgba;
        for (size_t i = 0; i < pixelCount; i++, p += 4) {
            p[0] = lutR[p[0]];
            p[1] = lutG[p[1]];
            p[2] = lutB[p[2]];
        }
    } else if (theme == K93ThemeModeEInk) {
        /* High-contrast E-Ink curve */
        uint8_t lut[256];
        for (int i = 0; i < 256; i++) {
            int v = (i - 20) * 255 / 215;
            if (v < 0) v = 0;
            if (v > 255) v = 255;
            lut[i] = (uint8_t)v;
        }
        uint8_t *p = rgba;
        for (size_t i = 0; i < pixelCount; i++, p += 4) {
            uint8_t g = (uint8_t)((p[0] * 77 + p[1] * 150 + p[2] * 29) >> 8);
            uint8_t c = lut[g];
            p[0] = c;
            p[1] = c;
            p[2] = c;
        }
    }
}

static void K93ApplyThemeToCGContext(CGContextRef ctx, CGRect rect, K93ThemeMode theme) {
    if (theme == K93ThemeModeDay || CGRectIsEmpty(rect)) {
        return;
    }
    CGContextSaveGState(ctx);
    if (theme == K93ThemeModeNight) {
        /*
         * Pixel-format-independent Night theme matching K93ApplyThemeLUT:
         * 1) Difference with white (1,1,1) -> inv = 1 - C
         * 2) Multiply by (194/255, 194/255, 188/255)
         * 3) PlusLighter with (26/255, 26/255, 30/255)
         * Maps white paper -> #1A1A1E, black ink -> #DCDCD8 with zero blur!
         */
        CGContextSetBlendMode(ctx, kCGBlendModeDifference);
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
        CGContextFillRect(ctx, rect);

        CGContextSetBlendMode(ctx, kCGBlendModeMultiply);
        CGContextSetRGBFillColor(ctx, 194.0 / 255.0, 194.0 / 255.0, 188.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);

        CGContextSetBlendMode(ctx, kCGBlendModePlusLighter);
        CGContextSetRGBFillColor(ctx, 26.0 / 255.0, 26.0 / 255.0, 30.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);
    } else if (theme == K93ThemeModeSepia) {
        /* Warm paper tint matching K93ApplyThemeLUT: multiply RGB(246, 234, 206) */
        CGContextSetBlendMode(ctx, kCGBlendModeMultiply);
        CGContextSetRGBFillColor(ctx, 246.0 / 255.0, 234.0 / 255.0, 206.0 / 255.0, 1.0);
        CGContextFillRect(ctx, rect);
    } else if (theme == K93ThemeModeEInk) {
        /* Luminance grayscale + high-contrast curve matching (i - 20) * 255 / 215 */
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

#pragma mark - LRU Cache Helpers

- (NSString *)cacheKeyForPage:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                   targetSize:(CGSize)targetSize
                        scale:(CGFloat)scale
                        theme:(K93ThemeMode)theme {
    return [NSString stringWithFormat:@"%ld|%d,%d,%d,%d|%dx%d|%.1f|%ld",
            (long)pageIndex,
            (int)round(cropRect.origin.x), (int)round(cropRect.origin.y),
            (int)round(cropRect.size.width), (int)round(cropRect.size.height),
            (int)round(targetSize.width), (int)round(targetSize.height),
            (double)scale, (long)theme];
}

- (UIImage *)cachedImageForKey:(NSString *)key {
    __block UIImage *found = nil;
    dispatch_sync(_cacheQueue, ^{
        for (NSUInteger i = 0; i < self->_lruCache.count; i++) {
            K93PDFCacheEntry *e = self->_lruCache[i];
            if ([e.key isEqualToString:key]) {
                found = e.image;
                if (i != self->_lruCache.count - 1) {
                    [self->_lruCache removeObjectAtIndex:i];
                    [self->_lruCache addObject:e];
                }
                break;
            }
        }
    });
    return found;
}

- (void)storeImage:(UIImage *)image byteCost:(NSUInteger)byteCost forKey:(NSString *)key {
    if (image == nil || byteCost > kK93PDFMaxCacheBytes) return;
    dispatch_sync(_cacheQueue, ^{
        for (NSUInteger i = 0; i < self->_lruCache.count; i++) {
            if ([self->_lruCache[i].key isEqualToString:key]) {
                self->_cachedBytes -= self->_lruCache[i].byteCost;
                [self->_lruCache removeObjectAtIndex:i];
                break;
            }
        }
        while (self->_lruCache.count >= kK93PDFMaxCachePages ||
               (self->_cachedBytes + byteCost > kK93PDFMaxCacheBytes && self->_lruCache.count > 0)) {
            K93PDFCacheEntry *evict = self->_lruCache[0];
            self->_cachedBytes = (self->_cachedBytes >= evict.byteCost) ? (self->_cachedBytes - evict.byteCost) : 0;
            [self->_lruCache removeObjectAtIndex:0];
        }
        K93PDFCacheEntry *entry = [[K93PDFCacheEntry alloc] init];
        entry.key = key;
        entry.image = image;
        entry.byteCost = byteCost;
        [self->_lruCache addObject:entry];
        self->_cachedBytes += byteCost;
    });
}

#pragma mark - Page Rendering

- (UIImage *)renderPageLocked:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                   targetSize:(CGSize)targetSize
                        scale:(CGFloat)scale
                        theme:(K93ThemeMode)theme
                  outByteCost:(NSUInteger *)outByteCost {
    if (_document == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return nil;
    }
    CGPDFPageRef page = CGPDFDocumentGetPage(_document, (size_t)(pageIndex + 1));
    if (page == NULL) return nil;

    CGRect fullUpright = [self uprightRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullUpright)) return nil;

    if (CGRectIsEmpty(cropRect)) {
        cropRect = fullUpright;
    }

    CGFloat effScale = (scale > 0.1) ? scale : 1.0;
    CGFloat maxPxW = fmax(16.0, targetSize.width * effScale);
    CGFloat maxPxH = fmax(16.0, targetSize.height * effScale);

    /* Aspect-fit cropRect inside targetSize */
    CGFloat aspect = cropRect.size.width / cropRect.size.height;
    CGFloat pxW = maxPxW;
    CGFloat pxH = pxW / aspect;
    if (pxH > maxPxH) {
        pxH = maxPxH;
        pxW = pxH * aspect;
    }

    /* Strict bitmap cap for 512 MB iPad 2 */
    CGFloat maxDim = fmax(pxW, pxH);
    if (maxDim > kK93PDFMaxBitmapDim) {
        CGFloat shrink = kK93PDFMaxBitmapDim / maxDim;
        pxW *= shrink;
        pxH *= shrink;
    }

    NSInteger w = MAX(1, (NSInteger)round(pxW));
    NSInteger h = MAX(1, (NSInteger)round(pxH));
    size_t bytesPerRow = (size_t)w * 4U;
    size_t totalBytes = bytesPerRow * (size_t)h;

    uint8_t *rgba = (uint8_t *)malloc(totalBytes);
    if (rgba == NULL) return nil;
    memset(rgba, 255, totalBytes);

    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo info = (CGBitmapInfo)(kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef ctx = CGBitmapContextCreate(rgba, (size_t)w, (size_t)h, 8, bytesPerRow, rgb, info);
    CGColorSpaceRelease(rgb);

    if (ctx == NULL) {
        free(rgba);
        return nil;
    }

    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextSetRenderingIntent(ctx, kCGRenderingIntentDefault);

    CGFloat sx = (CGFloat)w / cropRect.size.width;
    CGFloat sy = (CGFloat)h / cropRect.size.height;

    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, -cropRect.origin.x * sx, -cropRect.origin.y * sy);
    CGRect scaledFull = CGRectMake(0, 0, fullUpright.size.width * sx, fullUpright.size.height * sy);
    CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, scaledFull, 0, true);
    CGContextConcatCTM(ctx, xform);
    CGContextDrawPDFPage(ctx, page);
    CGContextRestoreGState(ctx);

    K93ApplyThemeLUT(rgba, (size_t)w * (size_t)h, theme);

    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    free(rgba);

    if (cgImg == NULL) return nil;

    UIImage *image = [UIImage imageWithCGImage:cgImg scale:effScale orientation:UIImageOrientationUp];
    CGImageRelease(cgImg);

    if (outByteCost) {
        *outByteCost = (NSUInteger)totalBytes;
    }
    return image;
}

- (UIImage *)renderPage:(NSInteger)pageIndex
             targetSize:(CGSize)targetSize
                  scale:(CGFloat)scale
               cropMode:(K93PDFCropMode)cropMode
                  theme:(K93ThemeMode)theme {
    CGRect cropRect = [self autoCropBoxForPage:pageIndex mode:cropMode];
    if (CGRectIsEmpty(cropRect)) return nil;
    return [self renderPage:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme];
}

- (UIImage *)renderPage:(NSInteger)pageIndex
               cropRect:(CGRect)cropRect
             targetSize:(CGSize)targetSize
                  scale:(CGFloat)scale
                  theme:(K93ThemeMode)theme {
    if (pageIndex < 0 || pageIndex >= _pageCount) return nil;

    NSString *key = [self cacheKeyForPage:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme];
    UIImage *cached = [self cachedImageForKey:key];
    if (cached != nil) {
        return cached;
    }

    __block UIImage *img = nil;
    __block NSUInteger cost = 0;
    dispatch_sync(_pdfQueue, ^{
        img = [self renderPageLocked:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme outByteCost:&cost];
    });

    if (img != nil) {
        [self storeImage:img byteCost:cost forKey:key];
    }
    return img;
}

- (BOOL)drawPage:(NSInteger)pageIndex
        cropRect:(CGRect)cropRect
        inBounds:(CGRect)viewBounds
       inContext:(CGContextRef)ctx
           theme:(K93ThemeMode)theme
     cancelCheck:(BOOL (^)(void))cancelCheck {
    if (ctx == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return NO;
    }
    if (viewBounds.size.width <= 0.5 || viewBounds.size.height <= 0.5) {
        return NO;
    }
    if (cancelCheck && cancelCheck()) {
        return NO;
    }

    __block BOOL didDraw = NO;
    dispatch_sync(_pdfQueue, ^{
        if (cancelCheck && cancelCheck()) {
            return;
        }
        if (self->_document == NULL) {
            return;
        }
        CGPDFPageRef page = CGPDFDocumentGetPage(self->_document, (size_t)(pageIndex + 1));
        if (page == NULL) {
            return;
        }
        CGPDFPageRetain(page);

        CGRect fullUpright = [self uprightRectForPageLocked:pageIndex];
        if (CGRectIsEmpty(fullUpright) || fullUpright.size.width <= 0.5 || fullUpright.size.height <= 0.5) {
            CGPDFPageRelease(page);
            return;
        }

        CGRect effectiveCrop = cropRect;
        if (CGRectIsEmpty(effectiveCrop) || effectiveCrop.size.width <= 0.5 || effectiveCrop.size.height <= 0.5) {
            effectiveCrop = fullUpright;
        }

        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx, viewBounds);

        /* 1. Fill opaque white paper across clipped tile so PDF + blend modes operate on alpha=1.0 */
        CGContextSetBlendMode(ctx, kCGBlendModeNormal);
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
        CGContextFillRect(ctx, viewBounds);

        /* 2. Draw crisp vector PDF page using exact UIKit-flip + cropRect + rotation transform */
        CGContextSaveGState(ctx);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextSetRenderingIntent(ctx, kCGRenderingIntentDefault);
        CGContextSetShouldAntialias(ctx, true);
        CGContextSetAllowsAntialiasing(ctx, true);

        CGFloat sx = viewBounds.size.width / effectiveCrop.size.width;
        CGFloat sy = viewBounds.size.height / effectiveCrop.size.height;

        /* Flip UIKit top-left viewBounds into bottom-left PDF upright space */
        CGContextTranslateCTM(ctx, viewBounds.origin.x, viewBounds.origin.y + viewBounds.size.height);
        CGContextScaleCTM(ctx, 1.0, -1.0);

        /* Apply Smart Auto-Crop / Odd-Even crop origin offset and page rotation transform */
        CGContextTranslateCTM(ctx, -effectiveCrop.origin.x * sx, -effectiveCrop.origin.y * sy);
        CGRect scaledFull = CGRectMake(0.0, 0.0, fullUpright.size.width * sx, fullUpright.size.height * sy);
        CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, scaledFull, 0, true);
        CGContextConcatCTM(ctx, xform);

        CGContextDrawPDFPage(ctx, page);
        CGContextRestoreGState(ctx);

        /* 3. Apply Night / Sepia / E-Ink theme directly in tile context with zero vector blur */
        K93ApplyThemeToCGContext(ctx, viewBounds, theme);

        CGContextRestoreGState(ctx);

        CGPDFPageRelease(page);
        didDraw = YES;
    });
    return didDraw;
}

- (void)prerenderPageAsync:(NSInteger)pageIndex
                targetSize:(CGSize)targetSize
                     scale:(CGFloat)scale
                  cropMode:(K93PDFCropMode)cropMode
                     theme:(K93ThemeMode)theme {
    if (pageIndex < 0 || pageIndex >= _pageCount) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_pdfQueue, ^{
        K93PDFDocument *strongSelf = weakSelf;
        if (!strongSelf) return;
        CGRect cropRect = [strongSelf autoCropBoxForPageLocked:pageIndex mode:cropMode];
        if (CGRectIsEmpty(cropRect)) return;
        NSString *key = [strongSelf cacheKeyForPage:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme];
        if ([strongSelf cachedImageForKey:key] != nil) return;

        NSUInteger cost = 0;
        UIImage *img = [strongSelf renderPageLocked:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme outByteCost:&cost];
        if (img != nil) {
            [strongSelf storeImage:img byteCost:cost forKey:key];
        }
    });
}

- (UIImage *)thumbnailForCoverSize:(CGSize)size {
    if (_pageCount <= 0) return nil;
    CGSize target = (size.width > 10 && size.height > 10) ? size : CGSizeMake(240.0, 340.0);
    __block UIImage *img = nil;
    dispatch_sync(_pdfQueue, ^{
        CGRect full = [self uprightRectForPageLocked:0];
        img = [self renderPageLocked:0 cropRect:full targetSize:target scale:1.0 theme:K93ThemeModeDay outByteCost:NULL];
    });
    return img;
}

@end
