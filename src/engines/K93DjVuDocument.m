#import "K93DjVuDocument.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

#ifndef HAVE_DJVULIBRE
#define HAVE_DJVULIBRE 0
#endif

#if HAVE_DJVULIBRE
#include <libdjvu/ddjvuapi.h>
#include <libdjvu/miniexp.h>
#endif

static const NSUInteger kK93DjVuMaxCachePages   = 2;
static const NSUInteger kK93DjVuMaxCacheBytes   = 16 * 1024 * 1024; /* Strict < 16 MB bitmap budget for 512 MB iPad 2 */
#if HAVE_DJVULIBRE
static const unsigned long kK93DjVuInternalCacheBytes = 8 * 1024 * 1024; /* Bound DjVuLibre internal decoded page cache */
static const CGFloat    kK93DjVuMaxBitmapDim    = 2048.0;
static const NSInteger  kK93DjVuMaxTileDim      = 1024;
#endif

@interface K93DjVuCacheEntry : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, assign) NSUInteger byteCost;
@end

@implementation K93DjVuCacheEntry
@end

@interface K93DjVuPageMetrics : NSObject
@property (nonatomic, assign) CGSize size;
@property (nonatomic, assign) NSInteger dpi;
@end

@implementation K93DjVuPageMetrics
@end

@interface K93DjVuDocument () {
#if HAVE_DJVULIBRE
    ddjvu_context_t  *_context;
    ddjvu_document_t *_document;
    ddjvu_format_t   *_rgbaFormat;
    ddjvu_format_t   *_grayFormat;
    ddjvu_page_t     *_activePage;
    NSInteger         _activePageIndex;
#endif
    dispatch_queue_t _djvuQueue;
    dispatch_queue_t _cacheQueue;
    NSMutableArray<K93DjVuCacheEntry *> *_lruCache;
    NSUInteger _cachedBytes;
    NSMutableDictionary<NSNumber *, K93DjVuPageMetrics *> *_metricsCache;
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

@implementation K93DjVuDocument

#if HAVE_DJVULIBRE

#pragma mark - Theme Pixel LUT (Matches K93PDFDocument)

static void K93DjVuApplyThemeLUT(uint8_t *rgba, size_t pixelCount, K93ThemeMode theme) {
    if (theme == K93ThemeModeDay || rgba == NULL || pixelCount == 0) {
        return;
    }
    if (theme == K93ThemeModeNight) {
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

static void K93DjVuPumpMessages(ddjvu_context_t *ctx, BOOL wait) {
    if (ctx == NULL) return;
    if (wait) {
        (void)ddjvu_message_wait(ctx);
    }
    const ddjvu_message_t *msg = NULL;
    while ((msg = ddjvu_message_peek(ctx)) != NULL) {
        (void)msg;
        ddjvu_message_pop(ctx);
    }
}

static NSString *K93DjVuStringFromUTF8(const char *s) {
    if (s == NULL || s[0] == '\0') return @"";
    NSString *str = [NSString stringWithUTF8String:s];
    if (!str) {
        str = [[NSString alloc] initWithBytes:s length:strlen(s) encoding:NSISOLatin1StringEncoding];
    }
    return [str stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

#endif /* HAVE_DJVULIBRE */

#pragma mark - Lifecycle

- (nullable instancetype)initWithFilePath:(NSString *)filePath {
    self = [super init];
    if (!self) return nil;

#if !HAVE_DJVULIBRE
    (void)filePath;
    return nil;
#else
    if (filePath.length == 0) return nil;

    _context = ddjvu_context_create("K93Reader");
    if (_context == NULL) return nil;
    ddjvu_cache_set_size(_context, kK93DjVuInternalCacheBytes);

    const char *utf8Path = [filePath fileSystemRepresentation];
    if (utf8Path == NULL) {
        utf8Path = [filePath UTF8String];
    }
    _document = ddjvu_document_create_by_filename_utf8(_context, utf8Path, TRUE);
    if (_document == NULL) {
        ddjvu_context_release(_context);
        _context = NULL;
        return nil;
    }

    int guard = 0;
    while (!ddjvu_document_decoding_done(_document) && guard < 5000) {
        K93DjVuPumpMessages(_context, YES);
        guard++;
    }
    K93DjVuPumpMessages(_context, NO);

    if (ddjvu_document_decoding_error(_document)) {
        ddjvu_document_release(_document);
        _document = NULL;
        ddjvu_context_release(_context);
        _context = NULL;
        return nil;
    }

    int nPages = ddjvu_document_get_pagenum(_document);
    if (nPages <= 0) {
        ddjvu_document_release(_document);
        _document = NULL;
        ddjvu_context_release(_context);
        _context = NULL;
        return nil;
    }

    /* RGBA32 (little-endian: byte 0=R, 1=G, 2=B, 3=0xFF via xor mask) */
    unsigned int masks[4] = { 0x000000FFU, 0x0000FF00U, 0x00FF0000U, 0xFF000000U };
    _rgbaFormat = ddjvu_format_create(DDJVU_FORMAT_RGBMASK32, 4, masks);
    if (_rgbaFormat == NULL) {
        ddjvu_document_release(_document);
        ddjvu_context_release(_context);
        _document = NULL;
        _context = NULL;
        return nil;
    }
    ddjvu_format_set_row_order(_rgbaFormat, 1);
    ddjvu_format_set_y_direction(_rgbaFormat, 1);

    _grayFormat = ddjvu_format_create(DDJVU_FORMAT_GREY8, 0, NULL);
    if (_grayFormat != NULL) {
        ddjvu_format_set_row_order(_grayFormat, 1);
        ddjvu_format_set_y_direction(_grayFormat, 1);
    }

    _activePage = NULL;
    _activePageIndex = -1;
    _filePath = [filePath copy];
    _pageCount = (NSInteger)nPages;
    _title = @"";
    _author = @"";
    _tableOfContents = @[];

    _djvuQueue = dispatch_queue_create("org.olekkut.k93reader.djvu", DISPATCH_QUEUE_SERIAL);
    _cacheQueue = dispatch_queue_create("org.olekkut.k93reader.djvu.cache", DISPATCH_QUEUE_SERIAL);
    _lruCache = [NSMutableArray arrayWithCapacity:kK93DjVuMaxCachePages + 1];
    _metricsCache = [NSMutableDictionary dictionary];
    _perPageCropCache = [NSMutableDictionary dictionary];

    [self extractMetadataAndOutlineLocked];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryWarning:)
                                                 name:UIApplicationDidReceiveMemoryWarningNotification
                                               object:nil];
    return self;
#endif
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
#if HAVE_DJVULIBRE
    if (_activePage != NULL) {
        ddjvu_page_release(_activePage);
        _activePage = NULL;
    }
    if (_rgbaFormat != NULL) {
        ddjvu_format_release(_rgbaFormat);
        _rgbaFormat = NULL;
    }
    if (_grayFormat != NULL) {
        ddjvu_format_release(_grayFormat);
        _grayFormat = NULL;
    }
    if (_document != NULL) {
        ddjvu_document_release(_document);
        _document = NULL;
    }
    if (_context != NULL) {
        ddjvu_context_release(_context);
        _context = NULL;
    }
#endif
}

- (void)handleMemoryWarning:(NSNotification *)note {
    (void)note;
    [self clearCache];
}

- (void)clearCache {
    if (_cacheQueue) {
        dispatch_sync(_cacheQueue, ^{
            [self->_lruCache removeAllObjects];
            self->_cachedBytes = 0;
        });
    }
#if HAVE_DJVULIBRE
    if (_djvuQueue) {
        dispatch_sync(_djvuQueue, ^{
            if (self->_activePage != NULL) {
                ddjvu_page_release(self->_activePage);
                self->_activePage = NULL;
                self->_activePageIndex = -1;
            }
            if (self->_context != NULL) {
                ddjvu_cache_clear(self->_context);
            }
        });
    }
#endif
}

#if HAVE_DJVULIBRE

#pragma mark - Metadata & Outline (TOC)

- (NSDictionary<NSString *, NSNumber *> *)buildFileIdToPageMapLocked {
    NSMutableDictionary<NSString *, NSNumber *> *map = [NSMutableDictionary dictionary];
    int filenum = ddjvu_document_get_filenum(_document);
    for (int i = 0; i < filenum; i++) {
        ddjvu_fileinfo_t info;
        if (ddjvu_document_get_fileinfo(_document, i, &info) == DDJVU_JOB_OK) {
            if (info.type == 'P' && info.pageno >= 0) {
                if (info.id && info.id[0]) {
                    NSString *key = [NSString stringWithUTF8String:info.id];
                    if (key) map[key] = @(info.pageno);
                }
                if (info.name && info.name[0]) {
                    NSString *key = [NSString stringWithUTF8String:info.name];
                    if (key) map[key] = @(info.pageno);
                }
                if (info.title && info.title[0]) {
                    NSString *key = [NSString stringWithUTF8String:info.title];
                    if (key) map[key] = @(info.pageno);
                }
            }
        }
    }
    return map;
}

- (NSInteger)resolveOutlineURL:(NSString *)url fileMap:(NSDictionary<NSString *, NSNumber *> *)fileMap {
    if (url.length == 0) return -1;
    NSString *ref = url;
    if ([ref hasPrefix:@"#"]) {
        ref = [ref substringFromIndex:1];
    }
    if (ref.length == 0) return -1;

    /* Check if pure positive integer (1-based page number) */
    const char *cstr = [ref UTF8String];
    if (cstr != NULL && cstr[0] != '\0') {
        char *endp = NULL;
        long val = strtol(cstr, &endp, 10);
        if (endp != cstr && *endp == '\0' && val >= 1 && val <= _pageCount) {
            return (NSInteger)(val - 1);
        }
    }

    NSNumber *mapped = fileMap[ref];
    if (mapped != nil) {
        return [mapped integerValue];
    }
    return -1;
}

- (NSArray<K93TOCItem *> *)parseOutlineListLocked:(miniexp_t)list
                                            level:(NSInteger)level
                                          fileMap:(NSDictionary<NSString *, NSNumber *> *)fileMap
                                       itemBudget:(NSInteger *)budget {
    if (!miniexp_consp(list) || level > 8 || *budget <= 0) {
        return @[];
    }
    NSMutableArray<K93TOCItem *> *items = [NSMutableArray array];
    miniexp_t curr = list;

    while (miniexp_consp(curr) && *budget > 0) {
        miniexp_t entry = miniexp_car(curr);
        curr = miniexp_cdr(curr);

        if (!miniexp_consp(entry)) continue;
        (*budget)--;

        miniexp_t titleExp = miniexp_car(entry);
        miniexp_t rest = miniexp_cdr(entry);
        miniexp_t urlExp = miniexp_consp(rest) ? miniexp_car(rest) : miniexp_nil;
        miniexp_t childrenExp = miniexp_consp(rest) ? miniexp_cdr(rest) : miniexp_nil;

        NSString *title = miniexp_stringp(titleExp) ? K93DjVuStringFromUTF8(miniexp_to_str(titleExp)) : @"";
        NSString *url = miniexp_stringp(urlExp) ? K93DjVuStringFromUTF8(miniexp_to_str(urlExp)) : @"";
        NSInteger pageIdx = [self resolveOutlineURL:url fileMap:fileMap];

        K93TOCItem *toc = [[K93TOCItem alloc] init];
        toc.title = title.length > 0 ? title : [NSString stringWithFormat:@"Page %ld", (long)(pageIdx >= 0 ? pageIdx + 1 : 1)];
        toc.href = url;
        toc.pageIndex = pageIdx;
        toc.chapterIndex = pageIdx;
        toc.level = level;

        if (miniexp_consp(childrenExp)) {
            toc.children = [self parseOutlineListLocked:childrenExp level:level + 1 fileMap:fileMap itemBudget:budget];
        }
        [items addObject:toc];
    }

    return items;
}

- (void)extractMetadataAndOutlineLocked {
    /* Document metadata from shared annotations (non-blocking bounded wait) */
    miniexp_t anno = miniexp_dummy;
    int guard = 0;
    while ((anno = ddjvu_document_get_anno(_document, 1)) == miniexp_dummy && guard < 200) {
        K93DjVuPumpMessages(_context, YES);
        guard++;
    }
    if (anno != miniexp_dummy && anno != miniexp_nil && !miniexp_symbolp(anno)) {
        const char *titleKeys[] = { "title", "Title", "TITLE", NULL };
        for (int i = 0; titleKeys[i] != NULL; i++) {
            const char *val = ddjvu_anno_get_metadata(anno, miniexp_symbol(titleKeys[i]));
            if (val && val[0]) {
                self.title = K93DjVuStringFromUTF8(val);
                break;
            }
        }
        const char *authorKeys[] = { "author", "Author", "AUTHOR", "creator", "Creator", NULL };
        for (int i = 0; authorKeys[i] != NULL; i++) {
            const char *val = ddjvu_anno_get_metadata(anno, miniexp_symbol(authorKeys[i]));
            if (val && val[0]) {
                self.author = K93DjVuStringFromUTF8(val);
                break;
            }
        }
        ddjvu_miniexp_release(_document, anno);
    }

    /* Document outline (TOC) */
    miniexp_t outline = miniexp_dummy;
    guard = 0;
    while ((outline = ddjvu_document_get_outline(_document)) == miniexp_dummy && guard < 200) {
        K93DjVuPumpMessages(_context, YES);
        guard++;
    }
    if (miniexp_consp(outline)) {
        miniexp_t head = miniexp_car(outline);
        miniexp_t entries = outline;
        if (miniexp_symbolp(head)) {
            const char *sym = miniexp_to_name(head);
            if (sym && strcmp(sym, "bookmarks") == 0) {
                entries = miniexp_cdr(outline);
            }
        }
        NSDictionary<NSString *, NSNumber *> *fileMap = [self buildFileIdToPageMapLocked];
        NSInteger budget = 1024;
        self.tableOfContents = [self parseOutlineListLocked:entries level:0 fileMap:fileMap itemBudget:&budget];
        ddjvu_miniexp_release(_document, outline);
    }
}

#pragma mark - Page Metrics & Decoding

- (K93DjVuPageMetrics *)metricsForPageLocked:(NSInteger)pageIndex {
    if (_document == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return nil;
    }
    NSNumber *key = @(pageIndex);
    K93DjVuPageMetrics *cached = _metricsCache[key];
    if (cached != nil) {
        return cached;
    }

    ddjvu_pageinfo_t info;
    memset(&info, 0, sizeof(info));
    ddjvu_status_t st;
    int guard = 0;
    while ((st = ddjvu_document_get_pageinfo(_document, (int)pageIndex, &info)) < DDJVU_JOB_OK && guard < 2000) {
        K93DjVuPumpMessages(_context, YES);
        guard++;
    }
    K93DjVuPumpMessages(_context, NO);

    if (st == DDJVU_JOB_OK && info.width > 0 && info.height > 0) {
        K93DjVuPageMetrics *m = [[K93DjVuPageMetrics alloc] init];
        m.size = CGSizeMake((CGFloat)info.width, (CGFloat)info.height);
        m.dpi = (info.dpi > 0) ? (NSInteger)info.dpi : 300;
        if (_metricsCache.count > 512) {
            [_metricsCache removeAllObjects];
        }
        _metricsCache[key] = m;
        return m;
    }

    /* Fallback: decode page directly to query dimensions */
    ddjvu_page_t *page = [self decodedPageLocked:pageIndex];
    if (page == NULL) return nil;

    int pw = ddjvu_page_get_width(page);
    int ph = ddjvu_page_get_height(page);
    int dpi = ddjvu_page_get_resolution(page);
    if (pw <= 0 || ph <= 0) return nil;

    K93DjVuPageMetrics *m = [[K93DjVuPageMetrics alloc] init];
    m.size = CGSizeMake((CGFloat)pw, (CGFloat)ph);
    m.dpi = (dpi > 0) ? (NSInteger)dpi : 300;
    _metricsCache[key] = m;
    return m;
}

- (ddjvu_page_t *)decodedPageLocked:(NSInteger)pageIndex {
    if (_document == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return NULL;
    }
    if (_activePage != NULL && _activePageIndex == pageIndex) {
        return _activePage;
    }

    if (_activePage != NULL) {
        ddjvu_page_release(_activePage);
        _activePage = NULL;
        _activePageIndex = -1;
    }

    ddjvu_page_t *page = ddjvu_page_create_by_pageno(_document, (int)pageIndex);
    if (page == NULL) return NULL;

    int guard = 0;
    while (!ddjvu_page_decoding_done(page) && guard < 5000) {
        K93DjVuPumpMessages(_context, YES);
        guard++;
    }
    K93DjVuPumpMessages(_context, NO);

    if (ddjvu_page_decoding_error(page)) {
        ddjvu_page_release(page);
        return NULL;
    }

    _activePage = page;
    _activePageIndex = pageIndex;
    return _activePage;
}

#endif /* HAVE_DJVULIBRE */

#pragma mark - Public Geometry & Auto-Crop

- (CGSize)pageSizeForPage:(NSInteger)pageIndex {
#if !HAVE_DJVULIBRE
    (void)pageIndex;
    return CGSizeZero;
#else
    __block CGSize sz = CGSizeZero;
    dispatch_sync(_djvuQueue, ^{
        K93DjVuPageMetrics *m = [self metricsForPageLocked:pageIndex];
        if (m) sz = m.size;
    });
    return sz;
#endif
}

- (NSInteger)dpiForPage:(NSInteger)pageIndex {
#if !HAVE_DJVULIBRE
    (void)pageIndex;
    return 300;
#else
    __block NSInteger dpi = 300;
    dispatch_sync(_djvuQueue, ^{
        K93DjVuPageMetrics *m = [self metricsForPageLocked:pageIndex];
        if (m) dpi = m.dpi;
    });
    return dpi;
#endif
}

- (CGRect)mediaBoxForPage:(NSInteger)pageIndex {
    CGSize sz = [self pageSizeForPage:pageIndex];
    if (sz.width <= 0.0 || sz.height <= 0.0) return CGRectZero;
    return CGRectMake(0.0, 0.0, sz.width, sz.height);
}

#if HAVE_DJVULIBRE

- (CGRect)fullRectForPageLocked:(NSInteger)pageIndex {
    K93DjVuPageMetrics *m = [self metricsForPageLocked:pageIndex];
    if (!m || m.size.width <= 1.0 || m.size.height <= 1.0) return CGRectZero;
    return CGRectMake(0.0, 0.0, m.size.width, m.size.height);
}

- (CGRect)computeTightCropBoxForPageLocked:(NSInteger)pageIndex {
    NSNumber *key = @(pageIndex);
    NSValue *cached = _perPageCropCache[key];
    if (cached != nil) {
        return [cached CGRectValue];
    }

    CGRect fullRect = [self fullRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullRect)) return CGRectZero;

    ddjvu_page_t *page = [self decodedPageLocked:pageIndex];
    if (page == NULL || _grayFormat == NULL) return fullRect;

    /* Fast ~180px wide 8-bit grayscale scan (~45 KB RAM) */
    const NSInteger thumbW = 180;
    NSInteger thumbH = (NSInteger)llround((fullRect.size.height / fullRect.size.width) * (CGFloat)thumbW);
    if (thumbH < 32) thumbH = 32;
    if (thumbH > 360) thumbH = 360;

    size_t bufSize = (size_t)(thumbW * thumbH);
    uint8_t *pixels = (uint8_t *)malloc(bufSize);
    if (pixels == NULL) return fullRect;
    memset(pixels, 255, bufSize);

    ddjvu_rect_t prect = { 0, 0, (unsigned int)thumbW, (unsigned int)thumbH };
    ddjvu_rect_t rrect = prect;
    int rendered = ddjvu_page_render(page, DDJVU_RENDER_COLOR, &prect, &rrect,
                                     _grayFormat, (unsigned long)thumbW, (char *)pixels);
    if (!rendered) {
        free(pixels);
        return fullRect;
    }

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
        /* Both DjVu GREY8 rows and fullRect use top-left origin */
        CGFloat x0 = ((CGFloat)minX / (CGFloat)thumbW) * fullRect.size.width;
        CGFloat x1 = ((CGFloat)(maxX + 1) / (CGFloat)thumbW) * fullRect.size.width;
        CGFloat y0 = ((CGFloat)minY / (CGFloat)thumbH) * fullRect.size.height;
        CGFloat y1 = ((CGFloat)(maxY + 1) / (CGFloat)thumbH) * fullRect.size.height;

        CGFloat padX = fullRect.size.width * 0.02;
        CGFloat padY = fullRect.size.height * 0.02;

        x0 = fmax(0.0, x0 - padX);
        x1 = fmin(fullRect.size.width, x1 + padX);
        y0 = fmax(0.0, y0 - padY);
        y1 = fmin(fullRect.size.height, y1 + padY);

        CGFloat cw = x1 - x0;
        CGFloat ch = y1 - y0;

        if (cw >= fullRect.size.width * 0.15 && ch >= fullRect.size.height * 0.10) {
            result = CGRectMake(x0, y0, cw, ch);
        }
    }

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
            if (!CGRectIsEmpty(r)) {
                evenUnion = CGRectIsNull(evenUnion) ? r : CGRectUnion(evenUnion, r);
                sampledEven++;
            }
        } else if ((i % 2) == 1 && sampledOdd < 6) {
            CGRect r = [self computeTightCropBoxForPageLocked:i];
            if (!CGRectIsEmpty(r)) {
                oddUnion = CGRectIsNull(oddUnion) ? r : CGRectUnion(oddUnion, r);
                sampledOdd++;
            }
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
    CGRect fullRect = [self fullRectForPageLocked:pageIndex];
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

#endif /* HAVE_DJVULIBRE */

- (CGRect)autoCropBoxForPage:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode {
#if !HAVE_DJVULIBRE
    (void)pageIndex;
    (void)cropMode;
    return CGRectZero;
#else
    __block CGRect result = CGRectZero;
    dispatch_sync(_djvuQueue, ^{
        result = [self autoCropBoxForPageLocked:pageIndex mode:cropMode];
    });
    return result;
#endif
}

#pragma mark - LRU Bitmap Cache

- (NSString *)cacheKeyForPage:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                   targetSize:(CGSize)targetSize
                        scale:(CGFloat)scale
                        theme:(K93ThemeMode)theme {
    return [NSString stringWithFormat:@"%ld|%d,%d,%d,%d|%dx%d|%.1f|%ld",
            (long)pageIndex,
            (int)llround(cropRect.origin.x), (int)llround(cropRect.origin.y),
            (int)llround(cropRect.size.width), (int)llround(cropRect.size.height),
            (int)llround(targetSize.width), (int)llround(targetSize.height),
            (double)scale, (long)theme];
}

- (nullable UIImage *)cachedImageForKey:(NSString *)key {
    if (!_cacheQueue) return nil;
    __block UIImage *found = nil;
    dispatch_sync(_cacheQueue, ^{
        for (NSUInteger i = 0; i < self->_lruCache.count; i++) {
            K93DjVuCacheEntry *e = self->_lruCache[i];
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
    if (!_cacheQueue || image == nil || byteCost > kK93DjVuMaxCacheBytes) return;
    dispatch_sync(_cacheQueue, ^{
        for (NSUInteger i = 0; i < self->_lruCache.count; i++) {
            if ([self->_lruCache[i].key isEqualToString:key]) {
                self->_cachedBytes -= self->_lruCache[i].byteCost;
                [self->_lruCache removeObjectAtIndex:i];
                break;
            }
        }
        while (self->_lruCache.count >= kK93DjVuMaxCachePages ||
               (self->_cachedBytes + byteCost > kK93DjVuMaxCacheBytes && self->_lruCache.count > 0)) {
            K93DjVuCacheEntry *evict = self->_lruCache[0];
            self->_cachedBytes = (self->_cachedBytes >= evict.byteCost) ? (self->_cachedBytes - evict.byteCost) : 0;
            [self->_lruCache removeObjectAtIndex:0];
        }
        K93DjVuCacheEntry *entry = [[K93DjVuCacheEntry alloc] init];
        entry.key = key;
        entry.image = image;
        entry.byteCost = byteCost;
        [self->_lruCache addObject:entry];
        self->_cachedBytes += byteCost;
    });
}

#pragma mark - On-Demand Tile & Region Rendering

#if HAVE_DJVULIBRE

/*
 * Renders exact sub-rectangle `subRect` (in top-left full page pixel coordinates)
 * into a freshly created CGImageRef of `outW x outH` pixels.
 * Uses ddjvu_page_render() directly on the tile rect so zoomed tiles stay crisp at 1x..8x
 * while only allocating `outW * outH * 4` bytes (typically <= 1 MB for 512x512 tiles).
 */
- (nullable CGImageRef)createCGImageLockedForPage:(NSInteger)pageIndex
                                          subRect:(CGRect)subRect
                                       pixelWidth:(NSInteger)outW
                                      pixelHeight:(NSInteger)outH
                                            theme:(K93ThemeMode)theme
                                      outByteCost:(NSUInteger *)outByteCost CF_RETURNS_RETAINED {
    if (_document == NULL || _rgbaFormat == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return NULL;
    }
    if (outW <= 0 || outH <= 0) return NULL;

    CGRect fullRect = [self fullRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullRect)) return NULL;

    if (CGRectIsEmpty(subRect)) {
        subRect = fullRect;
    }
    CGRect clampedSub = CGRectIntersection(subRect, fullRect);
    if (CGRectIsEmpty(clampedSub) || clampedSub.size.width < 1.0 || clampedSub.size.height < 1.0) {
        return NULL;
    }

    ddjvu_page_t *page = [self decodedPageLocked:pageIndex];
    if (page == NULL) return NULL;

    double sx = (double)outW / (double)clampedSub.size.width;
    double sy = (double)outH / (double)clampedSub.size.height;

    unsigned int fullPxW = (unsigned int)MAX(1L, llround((double)fullRect.size.width * sx));
    unsigned int fullPxH = (unsigned int)MAX(1L, llround((double)fullRect.size.height * sy));

    int rx = (int)llround((double)clampedSub.origin.x * sx);
    int ry = (int)llround((double)clampedSub.origin.y * sy);
    unsigned int rw = (unsigned int)outW;
    unsigned int rh = (unsigned int)outH;

    if (rx < 0) rx = 0;
    if (ry < 0) ry = 0;
    if ((unsigned int)rx >= fullPxW) rx = (int)(fullPxW - 1);
    if ((unsigned int)ry >= fullPxH) ry = (int)(fullPxH - 1);
    if ((unsigned int)rx + rw > fullPxW) {
        fullPxW = (unsigned int)rx + rw;
    }
    if ((unsigned int)ry + rh > fullPxH) {
        fullPxH = (unsigned int)ry + rh;
    }

    size_t rowBytes = (size_t)outW * 4U;
    size_t totalBytes = rowBytes * (size_t)outH;
    uint8_t *rgba = (uint8_t *)malloc(totalBytes);
    if (rgba == NULL) return NULL;
    memset(rgba, 255, totalBytes);

    ddjvu_rect_t pagerect = { 0, 0, fullPxW, fullPxH };
    ddjvu_rect_t renderrect = { rx, ry, rw, rh };

    int ok = ddjvu_page_render(page, DDJVU_RENDER_COLOR, &pagerect, &renderrect,
                               _rgbaFormat, (unsigned long)rowBytes, (char *)rgba);
    if (!ok) {
        /* Page may be blank/white if render returned 0; keep clean white buffer */
        memset(rgba, 255, totalBytes);
    }

    K93DjVuApplyThemeLUT(rgba, (size_t)outW * (size_t)outH, theme);

    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo info = (CGBitmapInfo)(kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef ctx = CGBitmapContextCreate(rgba, (size_t)outW, (size_t)outH, 8, rowBytes, rgb, info);
    CGColorSpaceRelease(rgb);

    CGImageRef cgImg = NULL;
    if (ctx != NULL) {
        cgImg = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
    }
    free(rgba);

    if (cgImg != NULL && outByteCost != NULL) {
        *outByteCost = (NSUInteger)totalBytes;
    }
    return cgImg;
}

- (nullable UIImage *)renderPageLocked:(NSInteger)pageIndex
                              cropRect:(CGRect)cropRect
                            targetSize:(CGSize)targetSize
                                 scale:(CGFloat)scale
                                 theme:(K93ThemeMode)theme
                           outByteCost:(NSUInteger *)outByteCost {
    CGRect fullRect = [self fullRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullRect)) return nil;
    if (CGRectIsEmpty(cropRect)) cropRect = fullRect;

    CGFloat effScale = (scale > 0.1) ? scale : 1.0;
    CGFloat maxPxW = fmax(16.0, targetSize.width * effScale);
    CGFloat maxPxH = fmax(16.0, targetSize.height * effScale);

    CGFloat aspect = cropRect.size.width / fmax(1.0, cropRect.size.height);
    CGFloat pxW = maxPxW;
    CGFloat pxH = pxW / aspect;
    if (pxH > maxPxH) {
        pxH = maxPxH;
        pxW = pxH * aspect;
    }

    CGFloat maxDim = fmax(pxW, pxH);
    if (maxDim > kK93DjVuMaxBitmapDim) {
        CGFloat shrink = kK93DjVuMaxBitmapDim / maxDim;
        pxW *= shrink;
        pxH *= shrink;
    }

    NSInteger w = MAX(1, (NSInteger)llround(pxW));
    NSInteger h = MAX(1, (NSInteger)llround(pxH));

    CGImageRef cgImg = [self createCGImageLockedForPage:pageIndex
                                                subRect:cropRect
                                             pixelWidth:w
                                            pixelHeight:h
                                                  theme:theme
                                            outByteCost:outByteCost];
    if (cgImg == NULL) return nil;

    UIImage *img = [UIImage imageWithCGImage:cgImg scale:effScale orientation:UIImageOrientationUp];
    CGImageRelease(cgImg);
    return img;
}

#endif /* HAVE_DJVULIBRE */

- (nullable CGImageRef)createTileImageForPage:(NSInteger)pageIndex
                                     cropRect:(CGRect)cropRect
                               normalizedTile:(CGRect)normalizedTile
                                    pixelSize:(CGSize)pixelSize
                                        theme:(K93ThemeMode)theme CF_RETURNS_RETAINED {
#if !HAVE_DJVULIBRE
    (void)pageIndex; (void)cropRect; (void)normalizedTile; (void)pixelSize; (void)theme;
    return NULL;
#else
    if (pageIndex < 0 || pageIndex >= _pageCount) return NULL;
    if (normalizedTile.size.width <= 0.0 || normalizedTile.size.height <= 0.0) return NULL;

    NSInteger pxW = MAX(1, MIN(kK93DjVuMaxTileDim, (NSInteger)llround(pixelSize.width)));
    NSInteger pxH = MAX(1, MIN(kK93DjVuMaxTileDim, (NSInteger)llround(pixelSize.height)));

    __block CGImageRef result = NULL;
    dispatch_sync(_djvuQueue, ^{
        CGRect baseCrop = cropRect;
        if (CGRectIsEmpty(baseCrop)) {
            baseCrop = [self fullRectForPageLocked:pageIndex];
        }
        if (CGRectIsEmpty(baseCrop)) return;

        CGRect sub = CGRectMake(baseCrop.origin.x + normalizedTile.origin.x * baseCrop.size.width,
                                baseCrop.origin.y + normalizedTile.origin.y * baseCrop.size.height,
                                normalizedTile.size.width * baseCrop.size.width,
                                normalizedTile.size.height * baseCrop.size.height);

        result = [self createCGImageLockedForPage:pageIndex
                                          subRect:sub
                                       pixelWidth:pxW
                                      pixelHeight:pxH
                                            theme:theme
                                      outByteCost:NULL];
    });
    return result;
#endif
}

- (nullable UIImage *)renderPage:(NSInteger)pageIndex
                      targetSize:(CGSize)targetSize
                           scale:(CGFloat)scale
                        cropMode:(K93PDFCropMode)cropMode
                           theme:(K93ThemeMode)theme {
    CGRect cropRect = [self autoCropBoxForPage:pageIndex mode:cropMode];
    if (CGRectIsEmpty(cropRect)) return nil;
    return [self renderPage:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme];
}

- (nullable UIImage *)renderPage:(NSInteger)pageIndex
                        cropRect:(CGRect)cropRect
                      targetSize:(CGSize)targetSize
                           scale:(CGFloat)scale
                           theme:(K93ThemeMode)theme {
#if !HAVE_DJVULIBRE
    (void)pageIndex; (void)cropRect; (void)targetSize; (void)scale; (void)theme;
    return nil;
#else
    if (pageIndex < 0 || pageIndex >= _pageCount) return nil;

    NSString *key = [self cacheKeyForPage:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme];
    UIImage *cached = [self cachedImageForKey:key];
    if (cached != nil) return cached;

    __block UIImage *img = nil;
    __block NSUInteger cost = 0;
    dispatch_sync(_djvuQueue, ^{
        img = [self renderPageLocked:pageIndex
                            cropRect:cropRect
                          targetSize:targetSize
                               scale:scale
                               theme:theme
                         outByteCost:&cost];
    });

    if (img != nil) {
        [self storeImage:img byteCost:cost forKey:key];
    }
    return img;
#endif
}

- (void)prerenderPageAsync:(NSInteger)pageIndex
                targetSize:(CGSize)targetSize
                     scale:(CGFloat)scale
                  cropMode:(K93PDFCropMode)cropMode
                     theme:(K93ThemeMode)theme {
#if !HAVE_DJVULIBRE
    (void)pageIndex; (void)targetSize; (void)scale; (void)cropMode; (void)theme;
#else
    if (pageIndex < 0 || pageIndex >= _pageCount) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_djvuQueue, ^{
        K93DjVuDocument *strongSelf = weakSelf;
        if (!strongSelf) return;
        CGRect cropRect = [strongSelf autoCropBoxForPageLocked:pageIndex mode:cropMode];
        if (CGRectIsEmpty(cropRect)) return;
        NSString *key = [strongSelf cacheKeyForPage:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme];
        if ([strongSelf cachedImageForKey:key] != nil) return;

        NSUInteger cost = 0;
        UIImage *img = [strongSelf renderPageLocked:pageIndex
                                           cropRect:cropRect
                                         targetSize:targetSize
                                              scale:scale
                                              theme:theme
                                        outByteCost:&cost];
        if (img != nil) {
            [strongSelf storeImage:img byteCost:cost forKey:key];
        }
    });
#endif
}

- (nullable UIImage *)thumbnailForCoverSize:(CGSize)size {
#if !HAVE_DJVULIBRE
    (void)size;
    return nil;
#else
    if (_pageCount <= 0) return nil;
    CGSize target = (size.width > 10.0 && size.height > 10.0) ? size : CGSizeMake(240.0, 340.0);
    __block UIImage *img = nil;
    dispatch_sync(_djvuQueue, ^{
        CGRect full = [self fullRectForPageLocked:0];
        img = [self renderPageLocked:0 cropRect:full targetSize:target scale:1.0 theme:K93ThemeModeDay outByteCost:NULL];
    });
    return img;
#endif
}

#pragma mark - Self-Test Helper

+ (BOOL)runSelfTestForDjVuAtPath:(NSString *)path log:(NSMutableString *)log {
#if !HAVE_DJVULIBRE
    [log appendFormat:@"  FAIL DjVu: built without HAVE_DJVULIBRE (%@)\n", path.lastPathComponent ?: @""];
    return NO;
#else
    K93DjVuDocument *doc = [[K93DjVuDocument alloc] initWithFilePath:path];
    if (!doc || doc.pageCount <= 0) {
        [log appendFormat:@"  FAIL DjVu open: %@\n", path.lastPathComponent ?: @"(nil)"];
        return NO;
    }

    /* Try a few candidate pages (page 2, page 5, page 1) so sparse title/copyright pages never false-fail */
    NSInteger candidates[4];
    NSInteger candCount = 0;
    NSInteger rawCandidates[4] = {
        (doc.pageCount > 1) ? 1 : 0,
        (doc.pageCount > 4) ? 4 : 0,
        (doc.pageCount > 10) ? 10 : 0,
        0
    };
    for (int i = 0; i < 4; i++) {
        NSInteger p = rawCandidates[i];
        BOOL seen = NO;
        for (NSInteger j = 0; j < candCount; j++) {
            if (candidates[j] == p) { seen = YES; break; }
        }
        if (!seen && p >= 0 && p < doc.pageCount) {
            candidates[candCount++] = p;
        }
    }

    NSInteger testPage = candidates[0];
    CGSize pageSz = [doc pageSizeForPage:testPage];
    NSInteger dpi = [doc dpiForPage:testPage];
    if (pageSz.width < 10.0 || pageSz.height < 10.0) {
        [log appendFormat:@"  FAIL DjVu pageSize: %@ (%.0fx%.0f)\n",
         path.lastPathComponent, (double)pageSz.width, (double)pageSz.height];
        return NO;
    }

    CGRect crop = [doc autoCropBoxForPage:testPage mode:K93PDFCropModeAutoCrop];
    if (CGRectIsEmpty(crop) || crop.size.width < 10.0 || crop.size.height < 10.0) {
        [log appendFormat:@"  FAIL DjVu autoCrop: %@\n", path.lastPathComponent];
        return NO;
    }

    /* Render 4x zoomed 512x512 tile (1/4 width x 1/4 height of cropRect). Probe offsets across candidate pages. */
    CGPoint probes[] = {
        CGPointMake(0.25, 0.25),
        CGPointMake(0.375, 0.375),
        CGPointMake(0.10, 0.15),
        CGPointMake(0.35, 0.65),
        CGPointMake(0.60, 0.30)
    };
    double bestEdgeScore = 0.0;
    NSUInteger bestDarkPixels = 0;
    NSInteger bestPage = testPage;
    CGRect bestCrop = crop;
    CGSize bestPageSz = pageSz;
    NSInteger bestDpi = dpi;
    BOOL gotTile = NO;

    for (NSInteger ci = 0; ci < candCount; ci++) {
        NSInteger cp = candidates[ci];
        CGRect cCrop = (cp == testPage) ? crop : [doc autoCropBoxForPage:cp mode:K93PDFCropModeAutoCrop];
        if (CGRectIsEmpty(cCrop)) continue;

        for (size_t p = 0; p < sizeof(probes) / sizeof(probes[0]); p++) {
            CGRect normTile = CGRectMake(probes[p].x, probes[p].y, 0.25, 0.25);
            CGImageRef tile = [doc createTileImageForPage:cp
                                                 cropRect:cCrop
                                           normalizedTile:normTile
                                                pixelSize:CGSizeMake(512.0, 512.0)
                                                    theme:K93ThemeModeDay];
            if (!tile) continue;
            gotTile = YES;

            size_t w = CGImageGetWidth(tile);
            size_t h = CGImageGetHeight(tile);
            size_t bpr = CGImageGetBytesPerRow(tile);
            CFDataRef dataRef = CGDataProviderCopyData(CGImageGetDataProvider(tile));
            if (dataRef) {
                const uint8_t *bytes = CFDataGetBytePtr(dataRef);
                size_t len = (size_t)CFDataGetLength(dataRef);
                NSUInteger darkCount = 0;
                double gradSum = 0.0;
                NSUInteger gradSamples = 0;

                if (bytes && w >= 4 && h >= 4 && len >= bpr * h) {
                    for (size_t y = 1; y < h - 1; y++) {
                        const uint8_t *row = bytes + y * bpr;
                        const uint8_t *nextRow = bytes + (y + 1) * bpr;
                        for (size_t x = 1; x < w - 1; x++) {
                            const uint8_t *px = row + x * 4;
                            int lum = (px[0] * 77 + px[1] * 150 + px[2] * 29) >> 8;
                            if (lum < 220) darkCount++;
                            const uint8_t *pxR = row + (x + 1) * 4;
                            const uint8_t *pxD = nextRow + x * 4;
                            int lumR = (pxR[0] * 77 + pxR[1] * 150 + pxR[2] * 29) >> 8;
                            int lumD = (pxD[0] * 77 + pxD[1] * 150 + pxD[2] * 29) >> 8;
                            int g = abs(lum - lumR) + abs(lum - lumD);
                            if (g > 40) {
                                gradSum += (double)g;
                                gradSamples++;
                            }
                        }
                    }
                }
                CFRelease(dataRef);
                double edgeScore = (gradSamples > 0) ? (gradSum / (double)gradSamples) : 0.0;
                if (darkCount > bestDarkPixels) {
                    bestDarkPixels = darkCount;
                    bestEdgeScore = edgeScore;
                    bestPage = cp;
                    bestCrop = cCrop;
                    bestPageSz = [doc pageSizeForPage:cp];
                    bestDpi = [doc dpiForPage:cp];
                }
                if (darkCount >= 200 && edgeScore >= 60.0) {
                    CGImageRelease(tile);
                    goto doneProbing;
                }
            }
            CGImageRelease(tile);
        }
    }

doneProbing:
    [doc clearCache];

    if (!gotTile || bestDarkPixels < 20) {
        [log appendFormat:@"  FAIL DjVu 4x tile blank: %@ (pages=%ld, size=%.0fx%.0f, dark=%lu)\n",
         path.lastPathComponent, (long)doc.pageCount, (double)bestPageSz.width, (double)bestPageSz.height,
         (unsigned long)bestDarkPixels];
        return NO;
    }

    [log appendFormat:@"  PASS DjVu: %@ | pages=%ld | p%ld=%.0fx%.0f@%lddpi | crop=%.0fx%.0f | 4x-tile dark=%lu edge=%.1f | toc=%lu\n",
     path.lastPathComponent, (long)doc.pageCount, (long)(bestPage + 1),
     (double)bestPageSz.width, (double)bestPageSz.height, (long)bestDpi,
     (double)bestCrop.size.width, (double)bestCrop.size.height,
     (unsigned long)bestDarkPixels, bestEdgeScore, (unsigned long)doc.tableOfContents.count];
    return YES;
#endif
}

@end
