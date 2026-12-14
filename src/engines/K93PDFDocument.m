#import "K93PDFDocument.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

static const NSUInteger kK93PDFMaxCachePages   = 2;
static const NSUInteger kK93PDFMaxPreheatPages = 2;
static const NSUInteger kK93PDFMaxCacheBytes   = 16 * 1024 * 1024; /* Legacy render cache cap */
static const NSUInteger kK93PDFMaxPreheatBytes = 12 * 1024 * 1024; /* Strict 2-page 1x neighbor budget */
static const CGFloat    kK93PDFMaxBitmapDim    = 2048.0;

static NSUInteger K93PDFImageByteCost(UIImage *image) {
    if (!image) return 0;
    CGImageRef cg = image.CGImage;
    if (cg != NULL) {
        return (NSUInteger)(CGImageGetBytesPerRow(cg) * CGImageGetHeight(cg));
    }
    CGFloat w = fmax(1.0, image.size.width * fmax(1.0, image.scale));
    CGFloat h = fmax(1.0, image.size.height * fmax(1.0, image.scale));
    return (NSUInteger)(w * h * 4.0);
}

@interface K93PDFCacheEntry : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, assign) NSUInteger byteCost;
@end

@implementation K93PDFCacheEntry
@end

@interface K93PDFPreheatEntry : NSObject
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, assign) NSInteger viewportW;
@property (nonatomic, assign) NSInteger viewportH;
@property (nonatomic, assign) K93PDFCropMode cropMode;
@property (nonatomic, assign) K93ThemeMode theme;
@property (nonatomic, assign) CGRect cropRect;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, assign) NSUInteger byteCost;
@end

@implementation K93PDFPreheatEntry
@end

@interface K93PDFDocument () {
    CGPDFDocumentRef _document;
    dispatch_queue_t _pdfQueue;
    dispatch_queue_t _cacheQueue;
    dispatch_queue_t _preheatQueue;
    dispatch_group_t _preheatGroup;
    uint64_t _preheatGeneration;
    NSMutableArray<K93PDFCacheEntry *> *_lruCache;
    NSUInteger _cachedBytes;
    NSMutableArray<K93PDFPreheatEntry *> *_preheatCache;
    NSUInteger _preheatBytes;
    NSMutableDictionary<NSNumber *, NSValue *> *_uprightRectCache;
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
    _preheatQueue = dispatch_queue_create("org.olekkut.k93reader.pdf.preheat", DISPATCH_QUEUE_SERIAL);
    dispatch_set_target_queue(_preheatQueue, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));
    _preheatGroup = dispatch_group_create();
    _preheatGeneration = 1;
    _lruCache = [NSMutableArray arrayWithCapacity:kK93PDFMaxCachePages + 1];
    _preheatCache = [NSMutableArray arrayWithCapacity:kK93PDFMaxPreheatPages + 1];
    _uprightRectCache = [NSMutableDictionary dictionary];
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
    _preheatGeneration++;
    [_preheatCache removeAllObjects];
    _preheatBytes = 0;
    [_lruCache removeAllObjects];
    _cachedBytes = 0;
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
        self->_preheatGeneration++;
        [self->_preheatCache removeAllObjects];
        self->_preheatBytes = 0;
        [self->_lruCache removeAllObjects];
        self->_cachedBytes = 0;
        [self->_perPageCropCache removeAllObjects];
        [self->_uprightRectCache removeAllObjects];
        self->_hasOddEvenCrop = NO;
        self->_oddCropRect = CGRectZero;
        self->_evenCropRect = CGRectZero;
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
    NSNumber *key = @(pageIndex);
    __block NSValue *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        cached = self->_uprightRectCache[key];
    });
    if (cached != nil) {
        return [cached CGRectValue];
    }

    CGPDFPageRef page = CGPDFDocumentGetPage(_document, (size_t)(pageIndex + 1));
    if (page == NULL) return CGRectZero;

    CGRect box = CGPDFPageGetBoxRect(page, kCGPDFMediaBox);
    int rot = CGPDFPageGetRotationAngle(page) % 360;
    if (rot < 0) rot += 360;
    CGRect upright;
    if (rot == 90 || rot == 270) {
        upright = CGRectMake(0, 0, fabs(box.size.height), fabs(box.size.width));
    } else {
        upright = CGRectMake(0, 0, fabs(box.size.width), fabs(box.size.height));
    }
    dispatch_sync(_cacheQueue, ^{
        if (self->_uprightRectCache.count > 512) {
            [self->_uprightRectCache removeAllObjects];
        }
        self->_uprightRectCache[key] = [NSValue valueWithCGRect:upright];
    });
    return upright;
}

- (CGRect)mediaBoxForPage:(NSInteger)pageIndex {
    if (pageIndex < 0 || pageIndex >= _pageCount) {
        return CGRectZero;
    }
    __block NSValue *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        cached = self->_uprightRectCache[@(pageIndex)];
    });
    if (cached != nil) {
        return [cached CGRectValue];
    }
    __block CGRect rect = CGRectZero;
    dispatch_sync(_pdfQueue, ^{
        rect = [self uprightRectForPageLocked:pageIndex];
    });
    return rect;
}

+ (CGSize)targetSizeForCropRect:(CGRect)cropRect
                     inViewport:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode {
    if (viewportSize.width < 1.0 || viewportSize.height < 1.0) {
        return CGSizeZero;
    }
    CGFloat aspect = (cropRect.size.height > 0.5 && cropRect.size.width > 0.5)
        ? (cropRect.size.width / cropRect.size.height)
        : 0.75;
    if (cropMode == K93PDFCropModeFitWidth) {
        CGFloat fitH = viewportSize.width / fmax(0.1, aspect);
        return CGSizeMake(viewportSize.width, fitH);
    }
    if (viewportSize.width / viewportSize.height > aspect) {
        return CGSizeMake(viewportSize.height * aspect, viewportSize.height);
    }
    return CGSizeMake(viewportSize.width, viewportSize.width / fmax(0.1, aspect));
}

- (CGRect)computeTightCropBoxForPageLocked:(NSInteger)pageIndex {
    NSNumber *key = @(pageIndex);
    __block NSValue *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        cached = self->_perPageCropCache[key];
    });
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
    dispatch_sync(_cacheQueue, ^{
        if (self->_perPageCropCache.count > 256) {
            [self->_perPageCropCache removeAllObjects];
        }
        self->_perPageCropCache[key] = [NSValue valueWithCGRect:result];
    });
    return result;
}

- (void)ensureOddEvenCropLocked {
    __block BOOL alreadyComputed = NO;
    dispatch_sync(_cacheQueue, ^{
        alreadyComputed = self->_hasOddEvenCrop;
    });
    if (alreadyComputed || _pageCount <= 0) return;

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

    dispatch_sync(_cacheQueue, ^{
        self->_evenCropRect = evenUnion;
        self->_oddCropRect = oddUnion;
        self->_hasOddEvenCrop = YES;
    });
}

- (CGRect)autoCropBoxForPageLocked:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode {
    CGRect fullRect = [self uprightRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullRect)) return CGRectZero;

    if (cropMode == K93PDFCropModeAutoCrop) {
        return [self computeTightCropBoxForPageLocked:pageIndex];
    } else if (cropMode == K93PDFCropModeAutoCropOddEven) {
        [self ensureOddEvenCropLocked];
        __block CGRect parityRect = CGRectZero;
        dispatch_sync(_cacheQueue, ^{
            parityRect = ((pageIndex % 2) == 0) ? self->_evenCropRect : self->_oddCropRect;
        });
        CGRect clipped = CGRectIntersection(parityRect, fullRect);
        return CGRectIsEmpty(clipped) ? fullRect : clipped;
    }
    return fullRect;
}

- (CGRect)autoCropBoxForPage:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode {
    if (pageIndex < 0 || pageIndex >= _pageCount) {
        return CGRectZero;
    }
    /* Fast lock-free-of-render path: return cached Auto-Crop / upright rect without waiting on _pdfQueue */
    __block BOOL cacheHit = NO;
    __block CGRect cachedRect = CGRectZero;
    dispatch_sync(_cacheQueue, ^{
        if (cropMode == K93PDFCropModeAutoCrop) {
            NSValue *v = self->_perPageCropCache[@(pageIndex)];
            if (v != nil) {
                cachedRect = [v CGRectValue];
                cacheHit = YES;
            }
        } else if (cropMode == K93PDFCropModeAutoCropOddEven) {
            NSValue *fullVal = self->_uprightRectCache[@(pageIndex)];
            if (self->_hasOddEvenCrop && fullVal != nil) {
                CGRect fullRect = [fullVal CGRectValue];
                CGRect parityRect = ((pageIndex % 2) == 0) ? self->_evenCropRect : self->_oddCropRect;
                CGRect clipped = CGRectIntersection(parityRect, fullRect);
                cachedRect = CGRectIsEmpty(clipped) ? fullRect : clipped;
                cacheHit = YES;
            }
        } else {
            NSValue *fullVal = self->_uprightRectCache[@(pageIndex)];
            if (fullVal != nil) {
                cachedRect = [fullVal CGRectValue];
                cacheHit = YES;
            }
        }
    });
    if (cacheHit) {
        return cachedRect;
    }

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

- (nullable UIImage *)renderUnderlayForPage:(NSInteger)pageIndex
                                   cropRect:(CGRect)cropRect
                                 targetSize:(CGSize)targetSize
                                      theme:(K93ThemeMode)theme {
    if (pageIndex < 0 || pageIndex >= _pageCount) return nil;
    __block UIImage *img = nil;
    dispatch_sync(_pdfQueue, ^{
        img = [self renderPageLocked:pageIndex
                            cropRect:cropRect
                          targetSize:targetSize
                               scale:1.0
                               theme:theme
                         outByteCost:NULL];
    });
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

#pragma mark - Background (page±1) Pre-Heat & Strict 2-Page LRU Cache

- (BOOL)isGenerationCurrent:(uint64_t)generation {
    __block BOOL current = NO;
    dispatch_sync(_cacheQueue, ^{
        current = (self->_preheatGeneration == generation);
    });
    return current;
}

- (void)storePreheatEntryLocked:(K93PDFPreheatEntry *)entry {
    if (!entry || !entry.image || entry.byteCost > kK93PDFMaxPreheatBytes) {
        return;
    }
    /* Remove any existing entry for the same pageIndex */
    for (NSUInteger i = 0; i < _preheatCache.count; i++) {
        if (_preheatCache[i].pageIndex == entry.pageIndex) {
            NSUInteger oldCost = _preheatCache[i].byteCost;
            _preheatBytes = (_preheatBytes >= oldCost) ? (_preheatBytes - oldCost) : 0;
            [_preheatCache removeObjectAtIndex:i];
            break;
        }
    }
    /* Strict 2-page LRU cap + bounded byte budget */
    while (_preheatCache.count >= kK93PDFMaxPreheatPages ||
           (_preheatBytes + entry.byteCost > kK93PDFMaxPreheatBytes && _preheatCache.count > 0)) {
        K93PDFPreheatEntry *evict = _preheatCache[0];
        _preheatBytes = (_preheatBytes >= evict.byteCost) ? (_preheatBytes - evict.byteCost) : 0;
        [_preheatCache removeObjectAtIndex:0];
    }
    /* Keep total document bitmap footprint tightly bounded */
    while (_lruCache.count > 0 && (_cachedBytes + _preheatBytes + entry.byteCost > kK93PDFMaxCacheBytes)) {
        K93PDFCacheEntry *evict = _lruCache[0];
        _cachedBytes = (_cachedBytes >= evict.byteCost) ? (_cachedBytes - evict.byteCost) : 0;
        [_lruCache removeObjectAtIndex:0];
    }
    [_preheatCache addObject:entry];
    _preheatBytes += entry.byteCost;
}

- (void)cancelPendingPreheat {
    dispatch_sync(_cacheQueue, ^{
        self->_preheatGeneration++;
    });
}

- (nullable UIImage *)preheatedUnderlayForPage:(NSInteger)pageIndex
                                  viewportSize:(CGSize)viewportSize
                                      cropMode:(K93PDFCropMode)cropMode
                                         theme:(K93ThemeMode)theme
                                   outCropRect:(nullable CGRect *)outCropRect {
    if (pageIndex < 0 || pageIndex >= _pageCount ||
        viewportSize.width < 1.0 || viewportSize.height < 1.0) {
        return nil;
    }
    NSInteger vw = (NSInteger)llround(viewportSize.width);
    NSInteger vh = (NSInteger)llround(viewportSize.height);

    __block UIImage *foundImg = nil;
    __block CGRect foundCrop = CGRectZero;
    dispatch_sync(_cacheQueue, ^{
        for (NSUInteger i = 0; i < self->_preheatCache.count; i++) {
            K93PDFPreheatEntry *e = self->_preheatCache[i];
            if (e.pageIndex == pageIndex &&
                labs(e.viewportW - vw) <= 1 &&
                labs(e.viewportH - vh) <= 1 &&
                e.cropMode == cropMode &&
                e.theme == theme) {
                foundImg = e.image;
                foundCrop = e.cropRect;
                if (i != self->_preheatCache.count - 1) {
                    [self->_preheatCache removeObjectAtIndex:i];
                    [self->_preheatCache addObject:e];
                }
                break;
            }
        }
    });
    if (foundImg != nil && outCropRect != NULL) {
        *outCropRect = foundCrop;
    }
    return foundImg;
}

- (void)seedPreheatUnderlay:(UIImage *)image
                   cropRect:(CGRect)cropRect
                    forPage:(NSInteger)pageIndex
               viewportSize:(CGSize)viewportSize
                   cropMode:(K93PDFCropMode)cropMode
                      theme:(K93ThemeMode)theme {
    if (!image || pageIndex < 0 || pageIndex >= _pageCount ||
        viewportSize.width < 1.0 || viewportSize.height < 1.0) {
        return;
    }
    K93PDFPreheatEntry *entry = [[K93PDFPreheatEntry alloc] init];
    entry.pageIndex = pageIndex;
    entry.viewportW = (NSInteger)llround(viewportSize.width);
    entry.viewportH = (NSInteger)llround(viewportSize.height);
    entry.cropMode = cropMode;
    entry.theme = theme;
    entry.cropRect = cropRect;
    entry.image = image;
    entry.byteCost = K93PDFImageByteCost(image);

    dispatch_sync(_cacheQueue, ^{
        [self storePreheatEntryLocked:entry];
    });
}

- (void)preheatNeighborsForPage:(NSInteger)pageIndex
                   viewportSize:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode
                          theme:(K93ThemeMode)theme {
    if (_pageCount <= 1 || pageIndex < 0 || pageIndex >= _pageCount ||
        viewportSize.width < 10.0 || viewportSize.height < 10.0) {
        return;
    }

    NSInteger nextPage = (pageIndex + 1 < _pageCount) ? (pageIndex + 1) : -1;
    NSInteger prevPage = (pageIndex - 1 >= 0) ? (pageIndex - 1) : -1;
    NSInteger vw = (NSInteger)llround(viewportSize.width);
    NSInteger vh = (NSInteger)llround(viewportSize.height);

    __block uint64_t gen = 0;
    __block BOOL needNext = (nextPage >= 0);
    __block BOOL needPrev = (prevPage >= 0);

    dispatch_sync(_cacheQueue, ^{
        self->_preheatGeneration++;
        gen = self->_preheatGeneration;

        /* Evict anything outside {page-1, page+1} or mismatched viewport/cropMode/theme */
        for (NSInteger i = (NSInteger)self->_preheatCache.count - 1; i >= 0; i--) {
            K93PDFPreheatEntry *e = self->_preheatCache[(NSUInteger)i];
            BOOL isNeighbor = ((nextPage >= 0 && e.pageIndex == nextPage) ||
                               (prevPage >= 0 && e.pageIndex == prevPage));
            BOOL matchesParams = (labs(e.viewportW - vw) <= 1 &&
                                  labs(e.viewportH - vh) <= 1 &&
                                  e.cropMode == cropMode &&
                                  e.theme == theme);
            if (!isNeighbor || !matchesParams) {
                self->_preheatBytes = (self->_preheatBytes >= e.byteCost)
                    ? (self->_preheatBytes - e.byteCost) : 0;
                [self->_preheatCache removeObjectAtIndex:(NSUInteger)i];
            } else {
                if (e.pageIndex == nextPage) needNext = NO;
                if (e.pageIndex == prevPage) needPrev = NO;
            }
        }
    });

    if (!needNext && !needPrev) {
        return;
    }

    __weak typeof(self) weakSelf = self;
    dispatch_group_async(_preheatGroup, _preheatQueue, ^{
        NSInteger targets[2];
        NSInteger count = 0;
        if (needNext && nextPage >= 0) targets[count++] = nextPage;
        if (needPrev && prevPage >= 0) targets[count++] = prevPage;

        for (NSInteger i = 0; i < count; i++) {
            @autoreleasepool {
                K93PDFDocument *strongSelf = weakSelf;
                if (!strongSelf || ![strongSelf isGenerationCurrent:gen]) {
                    return;
                }
                NSInteger targetPage = targets[i];

                __block CGRect cropRect = CGRectZero;
                __block BOOL cancelled = NO;
                dispatch_sync(strongSelf->_pdfQueue, ^{
                    if (![strongSelf isGenerationCurrent:gen]) {
                        cancelled = YES;
                        return;
                    }
                    cropRect = [strongSelf autoCropBoxForPageLocked:targetPage mode:cropMode];
                });
                if (cancelled || CGRectIsEmpty(cropRect) || ![strongSelf isGenerationCurrent:gen]) {
                    if (cancelled || ![strongSelf isGenerationCurrent:gen]) return;
                    continue;
                }

                CGSize targetSize = [K93PDFDocument targetSizeForCropRect:cropRect
                                                               inViewport:viewportSize
                                                                 cropMode:cropMode];
                if (targetSize.width < 1.0 || targetSize.height < 1.0) {
                    continue;
                }

                __block UIImage *img = nil;
                __block NSUInteger cost = 0;
                dispatch_sync(strongSelf->_pdfQueue, ^{
                    if (![strongSelf isGenerationCurrent:gen]) {
                        cancelled = YES;
                        return;
                    }
                    img = [strongSelf renderPageLocked:targetPage
                                              cropRect:cropRect
                                            targetSize:targetSize
                                                 scale:1.0
                                                 theme:theme
                                           outByteCost:&cost];
                });
                if (cancelled || img == nil) {
                    if (cancelled) return;
                    continue;
                }

                K93PDFPreheatEntry *entry = [[K93PDFPreheatEntry alloc] init];
                entry.pageIndex = targetPage;
                entry.viewportW = vw;
                entry.viewportH = vh;
                entry.cropMode = cropMode;
                entry.theme = theme;
                entry.cropRect = cropRect;
                entry.image = img;
                entry.byteCost = (cost > 0) ? cost : K93PDFImageByteCost(img);

                dispatch_sync(strongSelf->_cacheQueue, ^{
                    if (strongSelf->_preheatGeneration != gen) {
                        return;
                    }
                    [strongSelf storePreheatEntryLocked:entry];
                });
            }
        }
    });
}

- (NSUInteger)preheatCacheCount {
    __block NSUInteger count = 0;
    dispatch_sync(_cacheQueue, ^{
        count = self->_preheatCache.count;
    });
    return count;
}

- (NSUInteger)preheatCacheBytes {
    __block NSUInteger bytes = 0;
    dispatch_sync(_cacheQueue, ^{
        bytes = self->_preheatBytes;
    });
    return bytes;
}

- (BOOL)hasPreheatedPage:(NSInteger)pageIndex {
    __block BOOL found = NO;
    dispatch_sync(_cacheQueue, ^{
        for (K93PDFPreheatEntry *e in self->_preheatCache) {
            if (e.pageIndex == pageIndex) {
                found = YES;
                break;
            }
        }
    });
    return found;
}

- (BOOL)waitForPreheatWithTimeout:(NSTimeInterval)timeout {
    if (timeout <= 0.0) {
        return (dispatch_group_wait(_preheatGroup, DISPATCH_TIME_NOW) == 0);
    }
    int64_t ns = (int64_t)(timeout * (double)NSEC_PER_SEC);
    return (dispatch_group_wait(_preheatGroup, dispatch_time(DISPATCH_TIME_NOW, ns)) == 0);
}

- (void)prerenderPageAsync:(NSInteger)pageIndex
                targetSize:(CGSize)targetSize
                     scale:(CGFloat)scale
                  cropMode:(K93PDFCropMode)cropMode
                     theme:(K93ThemeMode)theme {
    if (pageIndex < 0 || pageIndex >= _pageCount) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_preheatQueue, ^{
        K93PDFDocument *strongSelf = weakSelf;
        if (!strongSelf) return;
        __block CGRect cropRect = CGRectZero;
        dispatch_sync(strongSelf->_pdfQueue, ^{
            cropRect = [strongSelf autoCropBoxForPageLocked:pageIndex mode:cropMode];
        });
        if (CGRectIsEmpty(cropRect)) return;
        NSString *key = [strongSelf cacheKeyForPage:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme];
        if ([strongSelf cachedImageForKey:key] != nil) return;

        __block NSUInteger cost = 0;
        __block UIImage *img = nil;
        dispatch_sync(strongSelf->_pdfQueue, ^{
            img = [strongSelf renderPageLocked:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme outByteCost:&cost];
        });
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
