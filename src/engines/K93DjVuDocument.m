#import "K93DjVuDocument.h"
#import "K93ArticleFlow.h"
#import "K93PDFCropMath.h"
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
static const NSUInteger kK93DjVuMaxPreheatPages = 2;
static const NSUInteger kK93DjVuMaxCacheBytes   = 16 * 1024 * 1024; /* Strict < 16 MB bitmap budget for 512 MB iPad 2 */
static const NSUInteger kK93DjVuMaxPreheatBytes = 12 * 1024 * 1024; /* Strict 2-page 1x neighbor budget */
#if HAVE_DJVULIBRE
static const unsigned long kK93DjVuInternalCacheBytes = 8 * 1024 * 1024; /* Bound DjVuLibre internal decoded page cache */
static const CGFloat    kK93DjVuMaxBitmapDim    = 2048.0;
static const NSInteger  kK93DjVuMaxTileDim      = 1024;
#endif

static NSUInteger K93DjVuImageByteCost(UIImage *image) {
    if (!image) return 0;
    CGImageRef cg = image.CGImage;
    if (cg != NULL) {
        return (NSUInteger)(CGImageGetBytesPerRow(cg) * CGImageGetHeight(cg));
    }
    CGFloat w = fmax(1.0, image.size.width * fmax(1.0, image.scale));
    CGFloat h = fmax(1.0, image.size.height * fmax(1.0, image.scale));
    return (NSUInteger)(w * h * 4.0);
}

@interface K93DjVuCacheEntry : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, assign) NSUInteger byteCost;
@end

@implementation K93DjVuCacheEntry
@end

@interface K93DjVuPreheatEntry : NSObject
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, assign) NSInteger viewportW;
@property (nonatomic, assign) NSInteger viewportH;
@property (nonatomic, assign) K93PDFCropMode cropMode;
@property (nonatomic, assign) CGRect oddNormCrop;
@property (nonatomic, assign) CGRect evenNormCrop;
@property (nonatomic, assign) K93ScanEnhanceConfig enhanceConfig;
@property (nonatomic, assign) CGRect cropRect;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, assign) NSUInteger byteCost;
@end

@implementation K93DjVuPreheatEntry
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
    dispatch_queue_t _preheatQueue;
    dispatch_group_t _preheatGroup;
    uint64_t _preheatGeneration;
    NSMutableArray<K93DjVuCacheEntry *> *_lruCache;
    NSUInteger _cachedBytes;
    NSMutableArray<K93DjVuPreheatEntry *> *_preheatCache;
    NSUInteger _preheatBytes;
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
    _preheatQueue = dispatch_queue_create("org.olekkut.k93reader.djvu.preheat", DISPATCH_QUEUE_SERIAL);
    dispatch_set_target_queue(_preheatQueue, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));
    _preheatGroup = dispatch_group_create();
    _preheatGeneration = 1;
    _lruCache = [NSMutableArray arrayWithCapacity:kK93DjVuMaxCachePages + 1];
    _preheatCache = [NSMutableArray arrayWithCapacity:kK93DjVuMaxPreheatPages + 1];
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
    _preheatGeneration++;
    [_preheatCache removeAllObjects];
    _preheatBytes = 0;
    [_lruCache removeAllObjects];
    _cachedBytes = 0;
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
            self->_preheatGeneration++;
            [self->_preheatCache removeAllObjects];
            self->_preheatBytes = 0;
            [self->_lruCache removeAllObjects];
            self->_cachedBytes = 0;
            [self->_perPageCropCache removeAllObjects];
            self->_hasOddEvenCrop = NO;
            self->_oddCropRect = CGRectZero;
            self->_evenCropRect = CGRectZero;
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
    __block K93DjVuPageMetrics *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        cached = self->_metricsCache[key];
    });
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
        dispatch_sync(_cacheQueue, ^{
            if (self->_metricsCache.count > 512) {
                [self->_metricsCache removeAllObjects];
            }
            self->_metricsCache[key] = m;
        });
        return m;
    }

    /* Fallback: decode page directly to query dimensions */
    ddjvu_page_t *page = [self decodedPageLocked:pageIndex cancelCheck:nil];
    if (page == NULL) return nil;

    int pw = ddjvu_page_get_width(page);
    int ph = ddjvu_page_get_height(page);
    int dpi = ddjvu_page_get_resolution(page);
    if (pw <= 0 || ph <= 0) return nil;

    K93DjVuPageMetrics *m = [[K93DjVuPageMetrics alloc] init];
    m.size = CGSizeMake((CGFloat)pw, (CGFloat)ph);
    m.dpi = (dpi > 0) ? (NSInteger)dpi : 300;
    dispatch_sync(_cacheQueue, ^{
        self->_metricsCache[key] = m;
    });
    return m;
}

- (ddjvu_page_t *)decodedPageLocked:(NSInteger)pageIndex cancelCheck:(nullable BOOL (^)(void))cancelCheck {
    if (_document == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return NULL;
    }
    if (cancelCheck && cancelCheck()) {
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
        if (cancelCheck && cancelCheck()) {
            ddjvu_page_release(page);
            return NULL;
        }
        K93DjVuPumpMessages(_context, YES);
        guard++;
    }
    K93DjVuPumpMessages(_context, NO);

    if (ddjvu_page_decoding_error(page) || (cancelCheck && cancelCheck())) {
        ddjvu_page_release(page);
        return NULL;
    }

    _activePage = page;
    _activePageIndex = pageIndex;
    return _activePage;
}

/*
 * Decodes a temporary ddjvu_page_t for background pre-heat WITHOUT evicting _activePage
 * (so active CATiledLayer tile draws on currentPage never suffer cache thrash).
 * If outMustRelease is YES, caller must call ddjvu_page_release() when done.
 */
- (ddjvu_page_t *)acquirePageForPreheatLocked:(NSInteger)pageIndex
                                  cancelCheck:(nullable BOOL (^)(void))cancelCheck
                               outMustRelease:(BOOL *)outMustRelease {
    if (outMustRelease) *outMustRelease = NO;
    if (_document == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return NULL;
    }
    if (cancelCheck && cancelCheck()) {
        return NULL;
    }
    if (_activePage != NULL && _activePageIndex == pageIndex) {
        return _activePage;
    }

    ddjvu_page_t *page = ddjvu_page_create_by_pageno(_document, (int)pageIndex);
    if (page == NULL) return NULL;

    int guard = 0;
    while (!ddjvu_page_decoding_done(page) && guard < 5000) {
        if (cancelCheck && cancelCheck()) {
            ddjvu_page_release(page);
            return NULL;
        }
        K93DjVuPumpMessages(_context, YES);
        guard++;
    }
    K93DjVuPumpMessages(_context, NO);

    if (ddjvu_page_decoding_error(page) || (cancelCheck && cancelCheck())) {
        ddjvu_page_release(page);
        return NULL;
    }

    if (outMustRelease) *outMustRelease = YES;
    return page;
}

#endif /* HAVE_DJVULIBRE */

#pragma mark - Public Geometry & Auto-Crop

- (CGSize)pageSizeForPage:(NSInteger)pageIndex {
#if !HAVE_DJVULIBRE
    (void)pageIndex;
    return CGSizeZero;
#else
    if (pageIndex < 0 || pageIndex >= _pageCount) return CGSizeZero;
    __block K93DjVuPageMetrics *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        cached = self->_metricsCache[@(pageIndex)];
    });
    if (cached != nil) return cached.size;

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
    if (pageIndex < 0 || pageIndex >= _pageCount) return 300;
    __block K93DjVuPageMetrics *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        cached = self->_metricsCache[@(pageIndex)];
    });
    if (cached != nil) return cached.dpi;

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

#if HAVE_DJVULIBRE

- (CGRect)fullRectForPageLocked:(NSInteger)pageIndex {
    K93DjVuPageMetrics *m = [self metricsForPageLocked:pageIndex];
    if (!m || m.size.width <= 1.0 || m.size.height <= 1.0) return CGRectZero;
    return CGRectMake(0.0, 0.0, m.size.width, m.size.height);
}

- (CGRect)computeTightCropBoxForPageLocked:(NSInteger)pageIndex
                               usingPage:(nullable ddjvu_page_t *)providedPage {
    NSNumber *key = @(pageIndex);
    __block NSValue *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        cached = self->_perPageCropCache[key];
    });
    if (cached != nil) {
        return [cached CGRectValue];
    }

    CGRect fullRect = [self fullRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullRect)) return CGRectZero;

    ddjvu_page_t *page = providedPage ? providedPage : [self decodedPageLocked:pageIndex cancelCheck:nil];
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

    dispatch_sync(_cacheQueue, ^{
        if (self->_perPageCropCache.count > 256) {
            [self->_perPageCropCache removeAllObjects];
        }
        self->_perPageCropCache[key] = [NSValue valueWithCGRect:result];
    });
    return result;
}

- (CGRect)computeTightCropBoxForPageLocked:(NSInteger)pageIndex {
    return [self computeTightCropBoxForPageLocked:pageIndex usingPage:NULL];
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
            BOOL mustRel = NO;
            ddjvu_page_t *p = [self acquirePageForPreheatLocked:i cancelCheck:nil outMustRelease:&mustRel];
            CGRect r = (p != NULL) ? [self computeTightCropBoxForPageLocked:i usingPage:p] : CGRectZero;
            if (mustRel && p != NULL) ddjvu_page_release(p);
            if (!CGRectIsEmpty(r)) {
                evenUnion = CGRectIsNull(evenUnion) ? r : CGRectUnion(evenUnion, r);
                sampledEven++;
            }
        } else if ((i % 2) == 1 && sampledOdd < 6) {
            BOOL mustRel = NO;
            ddjvu_page_t *p = [self acquirePageForPreheatLocked:i cancelCheck:nil outMustRelease:&mustRel];
            CGRect r = (p != NULL) ? [self computeTightCropBoxForPageLocked:i usingPage:p] : CGRectZero;
            if (mustRel && p != NULL) ddjvu_page_release(p);
            if (!CGRectIsEmpty(r)) {
                oddUnion = CGRectIsNull(oddUnion) ? r : CGRectUnion(oddUnion, r);
                sampledOdd++;
            }
        }
    }

    if (CGRectIsNull(evenUnion) && _pageCount > 0) {
        BOOL mustRel = NO;
        ddjvu_page_t *p = [self acquirePageForPreheatLocked:0 cancelCheck:nil outMustRelease:&mustRel];
        evenUnion = (p != NULL) ? [self computeTightCropBoxForPageLocked:0 usingPage:p] : CGRectZero;
        if (mustRel && p != NULL) ddjvu_page_release(p);
    }
    if (CGRectIsNull(oddUnion)) {
        if (_pageCount > 1) {
            BOOL mustRel = NO;
            ddjvu_page_t *p = [self acquirePageForPreheatLocked:1 cancelCheck:nil outMustRelease:&mustRel];
            oddUnion = (p != NULL) ? [self computeTightCropBoxForPageLocked:1 usingPage:p] : evenUnion;
            if (mustRel && p != NULL) ddjvu_page_release(p);
        } else {
            oddUnion = evenUnion;
        }
    }

    dispatch_sync(_cacheQueue, ^{
        self->_evenCropRect = evenUnion;
        self->_oddCropRect = oddUnion;
        self->_hasOddEvenCrop = YES;
    });
}

- (CGRect)autoCropBoxForPageLocked:(NSInteger)pageIndex
                              mode:(K93PDFCropMode)cropMode
                         usingPage:(nullable ddjvu_page_t *)providedPage {
    CGRect fullRect = [self fullRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullRect)) return CGRectZero;

    if (cropMode == K93PDFCropModeAutoCrop) {
        return [self computeTightCropBoxForPageLocked:pageIndex usingPage:providedPage];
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

- (CGRect)autoCropBoxForPageLocked:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode {
    return [self autoCropBoxForPageLocked:pageIndex mode:cropMode usingPage:NULL];
}

#endif /* HAVE_DJVULIBRE */

- (CGRect)autoCropBoxForPage:(NSInteger)pageIndex mode:(K93PDFCropMode)cropMode {
#if !HAVE_DJVULIBRE
    (void)pageIndex;
    (void)cropMode;
    return CGRectZero;
#else
    if (pageIndex < 0 || pageIndex >= _pageCount) return CGRectZero;
    /* Fast lock-free-of-decode path: return cached Auto-Crop / metrics without waiting on _djvuQueue */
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
            K93DjVuPageMetrics *m = self->_metricsCache[@(pageIndex)];
            if (self->_hasOddEvenCrop && m != nil && m.size.width > 1.0 && m.size.height > 1.0) {
                CGRect fullRect = CGRectMake(0.0, 0.0, m.size.width, m.size.height);
                CGRect parityRect = ((pageIndex % 2) == 0) ? self->_evenCropRect : self->_oddCropRect;
                CGRect clipped = CGRectIntersection(parityRect, fullRect);
                cachedRect = CGRectIsEmpty(clipped) ? fullRect : clipped;
                cacheHit = YES;
            }
        } else {
            K93DjVuPageMetrics *m = self->_metricsCache[@(pageIndex)];
            if (m != nil && m.size.width > 1.0 && m.size.height > 1.0) {
                cachedRect = CGRectMake(0.0, 0.0, m.size.width, m.size.height);
                cacheHit = YES;
            }
        }
    });
    if (cacheHit) {
        return cachedRect;
    }

    __block CGRect result = CGRectZero;
    dispatch_sync(_djvuQueue, ^{
        result = [self autoCropBoxForPageLocked:pageIndex mode:cropMode];
    });
    return result;
#endif
}

- (CGRect)cropRectForPage:(NSInteger)pageIndex
                     mode:(K93PDFCropMode)cropMode
              oddNormCrop:(CGRect)oddNormCrop
             evenNormCrop:(CGRect)evenNormCrop {
    if (pageIndex < 0 || pageIndex >= _pageCount) {
        return CGRectZero;
    }
    if (cropMode == K93PDFCropModeManual || cropMode == K93PDFCropModeManualOddEven) {
        CGRect fullRect = [self mediaBoxForPage:pageIndex];
        if (CGRectIsEmpty(fullRect)) return CGRectZero;

        K93NormRect oddN = { (double)oddNormCrop.origin.x, (double)oddNormCrop.origin.y,
                             (double)oddNormCrop.size.width, (double)oddNormCrop.size.height };
        K93NormRect evenN = { (double)evenNormCrop.origin.x, (double)evenNormCrop.origin.y,
                              (double)evenNormCrop.size.width, (double)evenNormCrop.size.height };
        K93CropRectD fullD = { (double)fullRect.origin.x, (double)fullRect.origin.y,
                               (double)fullRect.size.width, (double)fullRect.size.height };
        /* DjVu page space uses top-left origin */
        K93CropRectD resD = k93_crop_resolve_manual_rect((int)pageIndex, (int)cropMode, oddN, evenN, fullD, 1);
        if (resD.w <= 0.5 || resD.h <= 0.5) {
            return fullRect;
        }
        return CGRectMake((CGFloat)resD.x, (CGFloat)resD.y, (CGFloat)resD.w, (CGFloat)resD.h);
    }
    return [self autoCropBoxForPage:pageIndex mode:cropMode];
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
                                        usingPage:(nullable ddjvu_page_t *)providedPage
                                          subRect:(CGRect)subRect
                                       pixelWidth:(NSInteger)outW
                                      pixelHeight:(NSInteger)outH
                                    enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
                                      cancelCheck:(nullable BOOL (^)(void))cancelCheck
                                      outByteCost:(NSUInteger *)outByteCost CF_RETURNS_RETAINED {
    if (_document == NULL || _rgbaFormat == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return NULL;
    }
    if (outW <= 0 || outH <= 0) return NULL;
    if (cancelCheck && cancelCheck()) return NULL;

    CGRect fullRect = [self fullRectForPageLocked:pageIndex];
    if (CGRectIsEmpty(fullRect)) return NULL;

    if (CGRectIsEmpty(subRect)) {
        subRect = fullRect;
    }
    CGRect clampedSub = CGRectIntersection(subRect, fullRect);
    if (CGRectIsEmpty(clampedSub) || clampedSub.size.width < 1.0 || clampedSub.size.height < 1.0) {
        return NULL;
    }

    ddjvu_page_t *page = providedPage ? providedPage : [self decodedPageLocked:pageIndex cancelCheck:cancelCheck];
    if (page == NULL) return NULL;
    if (cancelCheck && cancelCheck()) return NULL;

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

    [K93ScanEnhancer enhancePixels:rgba
                             width:(size_t)outW
                            height:(size_t)outH
                       bytesPerRow:rowBytes
                            layout:K93PixelLayoutRGBA
                            config:enhanceConfig];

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
                             usingPage:(nullable ddjvu_page_t *)providedPage
                              cropRect:(CGRect)cropRect
                            targetSize:(CGSize)targetSize
                                 scale:(CGFloat)scale
                         enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
                           cancelCheck:(nullable BOOL (^)(void))cancelCheck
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
                                              usingPage:providedPage
                                                subRect:cropRect
                                             pixelWidth:w
                                            pixelHeight:h
                                          enhanceConfig:enhanceConfig
                                            cancelCheck:cancelCheck
                                            outByteCost:outByteCost];
    if (cgImg == NULL) return nil;

    UIImage *img = [UIImage imageWithCGImage:cgImg scale:effScale orientation:UIImageOrientationUp];
    CGImageRelease(cgImg);
    return img;
}

- (nullable UIImage *)renderPageLocked:(NSInteger)pageIndex
                             usingPage:(nullable ddjvu_page_t *)providedPage
                              cropRect:(CGRect)cropRect
                            targetSize:(CGSize)targetSize
                                 scale:(CGFloat)scale
                                 theme:(K93ThemeMode)theme
                           cancelCheck:(nullable BOOL (^)(void))cancelCheck
                           outByteCost:(NSUInteger *)outByteCost {
    return [self renderPageLocked:pageIndex
                        usingPage:providedPage
                         cropRect:cropRect
                       targetSize:targetSize
                            scale:scale
                    enhanceConfig:K93ScanEnhanceConfigDefault(theme)
                      cancelCheck:cancelCheck
                      outByteCost:outByteCost];
}

- (nullable UIImage *)renderPageLocked:(NSInteger)pageIndex
                              cropRect:(CGRect)cropRect
                            targetSize:(CGSize)targetSize
                                 scale:(CGFloat)scale
                                 theme:(K93ThemeMode)theme
                           outByteCost:(NSUInteger *)outByteCost {
    return [self renderPageLocked:pageIndex
                        usingPage:NULL
                         cropRect:cropRect
                       targetSize:targetSize
                            scale:scale
                            theme:theme
                      cancelCheck:nil
                      outByteCost:outByteCost];
}

#endif /* HAVE_DJVULIBRE */

- (nullable CGImageRef)createTileImageForPage:(NSInteger)pageIndex
                                     cropRect:(CGRect)cropRect
                               normalizedTile:(CGRect)normalizedTile
                                    pixelSize:(CGSize)pixelSize
                                        theme:(K93ThemeMode)theme CF_RETURNS_RETAINED {
    return [self createTileImageForPage:pageIndex
                               cropRect:cropRect
                         normalizedTile:normalizedTile
                              pixelSize:pixelSize
                                  theme:theme
                            cancelCheck:nil];
}

- (nullable CGImageRef)createTileImageForPage:(NSInteger)pageIndex
                                     cropRect:(CGRect)cropRect
                               normalizedTile:(CGRect)normalizedTile
                                    pixelSize:(CGSize)pixelSize
                                        theme:(K93ThemeMode)theme
                                  cancelCheck:(nullable BOOL (^)(void))cancelCheck CF_RETURNS_RETAINED {
    return [self createTileImageForPage:pageIndex
                               cropRect:cropRect
                         normalizedTile:normalizedTile
                              pixelSize:pixelSize
                          enhanceConfig:K93ScanEnhanceConfigDefault(theme)
                            cancelCheck:cancelCheck];
}

- (nullable CGImageRef)createTileImageForPage:(NSInteger)pageIndex
                                     cropRect:(CGRect)cropRect
                               normalizedTile:(CGRect)normalizedTile
                                    pixelSize:(CGSize)pixelSize
                                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
                                  cancelCheck:(nullable BOOL (^)(void))cancelCheck CF_RETURNS_RETAINED {
#if !HAVE_DJVULIBRE
    (void)pageIndex; (void)cropRect; (void)normalizedTile; (void)pixelSize; (void)enhanceConfig; (void)cancelCheck;
    return NULL;
#else
    if (pageIndex < 0 || pageIndex >= _pageCount) return NULL;
    if (normalizedTile.size.width <= 0.0 || normalizedTile.size.height <= 0.0) return NULL;
    if (cancelCheck && cancelCheck()) return NULL;

    NSInteger pxW = MAX(1, MIN(kK93DjVuMaxTileDim, (NSInteger)llround(pixelSize.width)));
    NSInteger pxH = MAX(1, MIN(kK93DjVuMaxTileDim, (NSInteger)llround(pixelSize.height)));

    __block CGImageRef result = NULL;
    dispatch_sync(_djvuQueue, ^{
        if (cancelCheck && cancelCheck()) return;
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
                                        usingPage:NULL
                                          subRect:sub
                                       pixelWidth:pxW
                                      pixelHeight:pxH
                                    enhanceConfig:enhanceConfig
                                      cancelCheck:cancelCheck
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

- (nullable UIImage *)renderUnderlayForPage:(NSInteger)pageIndex
                                   cropRect:(CGRect)cropRect
                                 targetSize:(CGSize)targetSize
                                      theme:(K93ThemeMode)theme {
    return [self renderUnderlayForPage:pageIndex
                              cropRect:cropRect
                            targetSize:targetSize
                         enhanceConfig:K93ScanEnhanceConfigDefault(theme)];
}

- (nullable UIImage *)renderUnderlayForPage:(NSInteger)pageIndex
                                   cropRect:(CGRect)cropRect
                                 targetSize:(CGSize)targetSize
                              enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig {
#if !HAVE_DJVULIBRE
    (void)pageIndex; (void)cropRect; (void)targetSize; (void)enhanceConfig;
    return nil;
#else
    if (pageIndex < 0 || pageIndex >= _pageCount) return nil;
    __block UIImage *img = nil;
    dispatch_sync(_djvuQueue, ^{
        img = [self renderPageLocked:pageIndex
                           usingPage:NULL
                            cropRect:cropRect
                          targetSize:targetSize
                               scale:1.0
                       enhanceConfig:enhanceConfig
                         cancelCheck:nil
                         outByteCost:NULL];
    });
    return img;
#endif
}

#pragma mark - Background (page±1) Pre-Heat & Strict 2-Page LRU Cache

- (BOOL)isGenerationCurrent:(uint64_t)generation {
    if (!_cacheQueue) return NO;
    __block BOOL current = NO;
    dispatch_sync(_cacheQueue, ^{
        current = (self->_preheatGeneration == generation);
    });
    return current;
}

- (void)storePreheatEntryLocked:(K93DjVuPreheatEntry *)entry {
    if (!entry || !entry.image || entry.byteCost > kK93DjVuMaxPreheatBytes) {
        return;
    }
    for (NSUInteger i = 0; i < _preheatCache.count; i++) {
        if (_preheatCache[i].pageIndex == entry.pageIndex) {
            NSUInteger oldCost = _preheatCache[i].byteCost;
            _preheatBytes = (_preheatBytes >= oldCost) ? (_preheatBytes - oldCost) : 0;
            [_preheatCache removeObjectAtIndex:i];
            break;
        }
    }
    while (_preheatCache.count >= kK93DjVuMaxPreheatPages ||
           (_preheatBytes + entry.byteCost > kK93DjVuMaxPreheatBytes && _preheatCache.count > 0)) {
        K93DjVuPreheatEntry *evict = _preheatCache[0];
        _preheatBytes = (_preheatBytes >= evict.byteCost) ? (_preheatBytes - evict.byteCost) : 0;
        [_preheatCache removeObjectAtIndex:0];
    }
    while (_lruCache.count > 0 && (_cachedBytes + _preheatBytes + entry.byteCost > kK93DjVuMaxCacheBytes)) {
        K93DjVuCacheEntry *evict = _lruCache[0];
        _cachedBytes = (_cachedBytes >= evict.byteCost) ? (_cachedBytes - evict.byteCost) : 0;
        [_lruCache removeObjectAtIndex:0];
    }
    [_preheatCache addObject:entry];
    _preheatBytes += entry.byteCost;
}

static BOOL K93DjVuNormCropsMatch(K93PDFCropMode cropMode,
                                  CGRect oddA, CGRect evenA,
                                  CGRect oddB, CGRect evenB) {
    if (cropMode != K93PDFCropModeManual && cropMode != K93PDFCropModeManualOddEven) {
        return YES;
    }
    K93NormRect oa = { (double)oddA.origin.x, (double)oddA.origin.y, (double)oddA.size.width, (double)oddA.size.height };
    K93NormRect ob = { (double)oddB.origin.x, (double)oddB.origin.y, (double)oddB.size.width, (double)oddB.size.height };
    K93NormRect ea = { (double)evenA.origin.x, (double)evenA.origin.y, (double)evenA.size.width, (double)evenA.size.height };
    K93NormRect eb = { (double)evenB.origin.x, (double)evenB.origin.y, (double)evenB.size.width, (double)evenB.size.height };
    return (k93_crop_norm_rect_equal(oa, ob) && k93_crop_norm_rect_equal(ea, eb));
}

- (void)cancelPendingPreheat {
    if (!_cacheQueue) return;
    dispatch_sync(_cacheQueue, ^{
        self->_preheatGeneration++;
    });
}

- (void)invalidatePreheatCache {
    if (!_cacheQueue) return;
    dispatch_sync(_cacheQueue, ^{
        self->_preheatGeneration++;
        [self->_preheatCache removeAllObjects];
        self->_preheatBytes = 0;
    });
}

- (nullable UIImage *)preheatedUnderlayForPage:(NSInteger)pageIndex
                                  viewportSize:(CGSize)viewportSize
                                      cropMode:(K93PDFCropMode)cropMode
                                         theme:(K93ThemeMode)theme
                                   outCropRect:(nullable CGRect *)outCropRect {
    return [self preheatedUnderlayForPage:pageIndex
                             viewportSize:viewportSize
                                 cropMode:cropMode
                              oddNormCrop:CGRectZero
                             evenNormCrop:CGRectZero
                            enhanceConfig:K93ScanEnhanceConfigDefault(theme)
                              outCropRect:outCropRect];
}

- (nullable UIImage *)preheatedUnderlayForPage:(NSInteger)pageIndex
                                  viewportSize:(CGSize)viewportSize
                                      cropMode:(K93PDFCropMode)cropMode
                                 enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
                                   outCropRect:(nullable CGRect *)outCropRect {
    return [self preheatedUnderlayForPage:pageIndex
                             viewportSize:viewportSize
                                 cropMode:cropMode
                              oddNormCrop:CGRectZero
                             evenNormCrop:CGRectZero
                            enhanceConfig:enhanceConfig
                              outCropRect:outCropRect];
}

- (nullable UIImage *)preheatedUnderlayForPage:(NSInteger)pageIndex
                                  viewportSize:(CGSize)viewportSize
                                      cropMode:(K93PDFCropMode)cropMode
                                   oddNormCrop:(CGRect)oddNormCrop
                                  evenNormCrop:(CGRect)evenNormCrop
                                 enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
                                   outCropRect:(nullable CGRect *)outCropRect {
    if (!_cacheQueue || pageIndex < 0 || pageIndex >= _pageCount ||
        viewportSize.width < 1.0 || viewportSize.height < 1.0) {
        return nil;
    }
    NSInteger vw = (NSInteger)llround(viewportSize.width);
    NSInteger vh = (NSInteger)llround(viewportSize.height);

    __block UIImage *foundImg = nil;
    __block CGRect foundCrop = CGRectZero;
    dispatch_sync(_cacheQueue, ^{
        for (NSUInteger i = 0; i < self->_preheatCache.count; i++) {
            K93DjVuPreheatEntry *e = self->_preheatCache[i];
            if (e.pageIndex == pageIndex &&
                labs(e.viewportW - vw) <= 1 &&
                labs(e.viewportH - vh) <= 1 &&
                e.cropMode == cropMode &&
                K93DjVuNormCropsMatch(cropMode, e.oddNormCrop, e.evenNormCrop, oddNormCrop, evenNormCrop) &&
                K93ScanEnhanceConfigEqual(e.enhanceConfig, enhanceConfig)) {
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
    [self seedPreheatUnderlay:image
                     cropRect:cropRect
                      forPage:pageIndex
                 viewportSize:viewportSize
                     cropMode:cropMode
                  oddNormCrop:CGRectZero
                 evenNormCrop:CGRectZero
                enhanceConfig:K93ScanEnhanceConfigDefault(theme)];
}

- (void)seedPreheatUnderlay:(UIImage *)image
                   cropRect:(CGRect)cropRect
                    forPage:(NSInteger)pageIndex
               viewportSize:(CGSize)viewportSize
                   cropMode:(K93PDFCropMode)cropMode
              enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig {
    [self seedPreheatUnderlay:image
                     cropRect:cropRect
                      forPage:pageIndex
                 viewportSize:viewportSize
                     cropMode:cropMode
                  oddNormCrop:CGRectZero
                 evenNormCrop:CGRectZero
                enhanceConfig:enhanceConfig];
}

- (void)seedPreheatUnderlay:(UIImage *)image
                   cropRect:(CGRect)cropRect
                    forPage:(NSInteger)pageIndex
               viewportSize:(CGSize)viewportSize
                   cropMode:(K93PDFCropMode)cropMode
                oddNormCrop:(CGRect)oddNormCrop
               evenNormCrop:(CGRect)evenNormCrop
              enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig {
    if (!_cacheQueue || !image || pageIndex < 0 || pageIndex >= _pageCount ||
        viewportSize.width < 1.0 || viewportSize.height < 1.0) {
        return;
    }
    K93DjVuPreheatEntry *entry = [[K93DjVuPreheatEntry alloc] init];
    entry.pageIndex = pageIndex;
    entry.viewportW = (NSInteger)llround(viewportSize.width);
    entry.viewportH = (NSInteger)llround(viewportSize.height);
    entry.cropMode = cropMode;
    entry.oddNormCrop = oddNormCrop;
    entry.evenNormCrop = evenNormCrop;
    entry.enhanceConfig = enhanceConfig;
    entry.cropRect = cropRect;
    entry.image = image;
    entry.byteCost = K93DjVuImageByteCost(image);

    dispatch_sync(_cacheQueue, ^{
        [self storePreheatEntryLocked:entry];
    });
}

- (void)preheatNeighborsForPage:(NSInteger)pageIndex
                   viewportSize:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode
                          theme:(K93ThemeMode)theme {
    [self preheatNeighborsForPage:pageIndex
                     viewportSize:viewportSize
                         cropMode:cropMode
                      oddNormCrop:CGRectZero
                     evenNormCrop:CGRectZero
                    enhanceConfig:K93ScanEnhanceConfigDefault(theme)];
}

- (void)preheatNeighborsForPage:(NSInteger)pageIndex
                   viewportSize:(CGSize)viewportSize
                       cropMode:(K93PDFCropMode)cropMode
                    oddNormCrop:(CGRect)oddNormCrop
                   evenNormCrop:(CGRect)evenNormCrop
                  enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig {
#if !HAVE_DJVULIBRE
    (void)pageIndex; (void)viewportSize; (void)cropMode; (void)oddNormCrop; (void)evenNormCrop; (void)enhanceConfig;
#else
    if (!_cacheQueue || !_preheatQueue || _pageCount <= 1 ||
        pageIndex < 0 || pageIndex >= _pageCount ||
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

        for (NSInteger i = (NSInteger)self->_preheatCache.count - 1; i >= 0; i--) {
            K93DjVuPreheatEntry *e = self->_preheatCache[(NSUInteger)i];
            BOOL isNeighbor = ((nextPage >= 0 && e.pageIndex == nextPage) ||
                               (prevPage >= 0 && e.pageIndex == prevPage));
            BOOL matchesParams = (labs(e.viewportW - vw) <= 1 &&
                                  labs(e.viewportH - vh) <= 1 &&
                                  e.cropMode == cropMode &&
                                  K93DjVuNormCropsMatch(cropMode, e.oddNormCrop, e.evenNormCrop, oddNormCrop, evenNormCrop) &&
                                  K93ScanEnhanceConfigEqual(e.enhanceConfig, enhanceConfig));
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
                K93DjVuDocument *strongSelf = weakSelf;
                if (!strongSelf || ![strongSelf isGenerationCurrent:gen]) {
                    return;
                }
                NSInteger targetPage = targets[i];

                BOOL (^isCancelled)(void) = ^BOOL {
                    return ![strongSelf isGenerationCurrent:gen];
                };

                __block CGRect cropRect = CGRectZero;
                __block UIImage *img = nil;
                __block NSUInteger cost = 0;
                __block BOOL cancelled = NO;

                if (cropMode == K93PDFCropModeManual || cropMode == K93PDFCropModeManualOddEven) {
                    cropRect = [strongSelf cropRectForPage:targetPage
                                                      mode:cropMode
                                               oddNormCrop:oddNormCrop
                                              evenNormCrop:evenNormCrop];
                }

                dispatch_sync(strongSelf->_djvuQueue, ^{
                    if (isCancelled()) {
                        cancelled = YES;
                        return;
                    }
                    if (CGRectIsEmpty(cropRect) && cropMode == K93PDFCropModeAutoCropOddEven) {
                        [strongSelf ensureOddEvenCropLocked];
                        if (isCancelled()) {
                            cancelled = YES;
                            return;
                        }
                    }
                    BOOL mustRelease = NO;
                    ddjvu_page_t *tmpPage = [strongSelf acquirePageForPreheatLocked:targetPage
                                                                        cancelCheck:isCancelled
                                                                     outMustRelease:&mustRelease];
                    if (isCancelled()) {
                        if (mustRelease && tmpPage != NULL) ddjvu_page_release(tmpPage);
                        cancelled = YES;
                        return;
                    }
                    if (tmpPage == NULL) {
                        return;
                    }

                    if (CGRectIsEmpty(cropRect)) {
                        cropRect = [strongSelf autoCropBoxForPageLocked:targetPage
                                                                   mode:cropMode
                                                              usingPage:tmpPage];
                    }
                    if (!CGRectIsEmpty(cropRect) && !isCancelled()) {
                        CGSize targetSize = [K93DjVuDocument targetSizeForCropRect:cropRect
                                                                        inViewport:viewportSize
                                                                          cropMode:cropMode];
                        if (targetSize.width >= 1.0 && targetSize.height >= 1.0) {
                            img = [strongSelf renderPageLocked:targetPage
                                                     usingPage:tmpPage
                                                      cropRect:cropRect
                                                    targetSize:targetSize
                                                         scale:1.0
                                                 enhanceConfig:enhanceConfig
                                                   cancelCheck:isCancelled
                                                   outByteCost:&cost];
                        }
                    }

                    if (mustRelease) {
                        ddjvu_page_release(tmpPage);
                    }
                    if (isCancelled()) {
                        img = nil;
                        cancelled = YES;
                    }
                });

                if (cancelled) {
                    return;
                }
                if (img == nil || CGRectIsEmpty(cropRect)) {
                    continue;
                }

                K93DjVuPreheatEntry *entry = [[K93DjVuPreheatEntry alloc] init];
                entry.pageIndex = targetPage;
                entry.viewportW = vw;
                entry.viewportH = vh;
                entry.cropMode = cropMode;
                entry.oddNormCrop = oddNormCrop;
                entry.evenNormCrop = evenNormCrop;
                entry.enhanceConfig = enhanceConfig;
                entry.cropRect = cropRect;
                entry.image = img;
                entry.byteCost = (cost > 0) ? cost : K93DjVuImageByteCost(img);

                dispatch_sync(strongSelf->_cacheQueue, ^{
                    if (strongSelf->_preheatGeneration != gen) {
                        return;
                    }
                    [strongSelf storePreheatEntryLocked:entry];
                });
            }
        }
    });
#endif
}

- (NSUInteger)preheatCacheCount {
    if (!_cacheQueue) return 0;
    __block NSUInteger count = 0;
    dispatch_sync(_cacheQueue, ^{
        count = self->_preheatCache.count;
    });
    return count;
}

- (NSUInteger)preheatCacheBytes {
    if (!_cacheQueue) return 0;
    __block NSUInteger bytes = 0;
    dispatch_sync(_cacheQueue, ^{
        bytes = self->_preheatBytes;
    });
    return bytes;
}

- (BOOL)hasPreheatedPage:(NSInteger)pageIndex {
    if (!_cacheQueue) return NO;
    __block BOOL found = NO;
    dispatch_sync(_cacheQueue, ^{
        for (K93DjVuPreheatEntry *e in self->_preheatCache) {
            if (e.pageIndex == pageIndex) {
                found = YES;
                break;
            }
        }
    });
    return found;
}

- (BOOL)waitForPreheatWithTimeout:(NSTimeInterval)timeout {
    if (!_preheatGroup) return YES;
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
#if !HAVE_DJVULIBRE
    (void)pageIndex; (void)targetSize; (void)scale; (void)cropMode; (void)theme;
#else
    if (pageIndex < 0 || pageIndex >= _pageCount) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(_preheatQueue, ^{
        K93DjVuDocument *strongSelf = weakSelf;
        if (!strongSelf) return;
        __block CGRect cropRect = CGRectZero;
        __block UIImage *img = nil;
        __block NSUInteger cost = 0;
        __block NSString *key = nil;
        dispatch_sync(strongSelf->_djvuQueue, ^{
            if (cropMode == K93PDFCropModeAutoCropOddEven) {
                [strongSelf ensureOddEvenCropLocked];
            }
            BOOL mustRelease = NO;
            ddjvu_page_t *tmpPage = [strongSelf acquirePageForPreheatLocked:pageIndex
                                                                cancelCheck:nil
                                                             outMustRelease:&mustRelease];
            if (tmpPage == NULL) return;
            cropRect = [strongSelf autoCropBoxForPageLocked:pageIndex mode:cropMode usingPage:tmpPage];
            if (!CGRectIsEmpty(cropRect)) {
                key = [strongSelf cacheKeyForPage:pageIndex cropRect:cropRect targetSize:targetSize scale:scale theme:theme];
                if ([strongSelf cachedImageForKey:key] == nil) {
                    img = [strongSelf renderPageLocked:pageIndex
                                             usingPage:tmpPage
                                              cropRect:cropRect
                                            targetSize:targetSize
                                                 scale:scale
                                                 theme:theme
                                           cancelCheck:nil
                                           outByteCost:&cost];
                }
            }
            if (mustRelease) ddjvu_page_release(tmpPage);
        });
        if (img != nil && key != nil) {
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
