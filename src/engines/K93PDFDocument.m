#import "K93PDFDocument.h"
#import "K93ArticleFlow.h"
#import "K93PDFCropMath.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

@implementation K93PDFLink
- (instancetype)init {
    self = [super init];
    if (self) {
        _targetPageIndex = -1;
        _destinationName = @"";
    }
    return self;
}
@end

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
@property (nonatomic, assign) CGRect oddNormCrop;
@property (nonatomic, assign) CGRect evenNormCrop;
@property (nonatomic, assign) K93ScanEnhanceConfig enhanceConfig;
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
    NSMutableDictionary<NSNumber *, NSArray<K93PDFLink *> *> *_linkCache;
    CFMutableDictionaryRef _pageDictMap;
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
    _linkCache = [NSMutableDictionary dictionary];
    _pageDictMap = NULL;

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
    if (_pageDictMap != NULL) {
        CFRelease(_pageDictMap);
        _pageDictMap = NULL;
    }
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
        [self->_linkCache removeAllObjects];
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

- (CFDictionaryRef)ensurePageDictMapLocked {
    if (_pageDictMap != NULL) {
        return _pageDictMap;
    }
    _pageDictMap = CFDictionaryCreateMutable(kCFAllocatorDefault,
                                             (CFIndex)MAX(1, self.pageCount),
                                             NULL, NULL);
    for (NSInteger i = 0; i < self.pageCount; i++) {
        CGPDFPageRef page = CGPDFDocumentGetPage(_document, (size_t)(i + 1));
        if (page != NULL) {
            CGPDFDictionaryRef dict = CGPDFPageGetDictionary(page);
            if (dict != NULL) {
                CFDictionarySetValue(_pageDictMap, dict, (const void *)(uintptr_t)i);
            }
        }
    }
    return _pageDictMap;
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

    CFDictionaryRef pageDictMap = [self ensurePageDictMapLocked];
    NSInteger budget = 1024;
    self.tableOfContents = [self parseOutlineNode:first level:0 pageDictMap:pageDictMap itemBudget:&budget];
}

#pragma mark - Lazy Internal Hyperlink & Footnote Parsing (/Annots, /Names -> /Dests)

static int k93_pdf_compare_bytes(const unsigned char *a, size_t aLen,
                                 const unsigned char *b, size_t bLen) {
    size_t minLen = (aLen < bLen) ? aLen : bLen;
    if (minLen > 0) {
        int cmp = memcmp(a, b, minLen);
        if (cmp != 0) return cmp;
    }
    if (aLen < bLen) return -1;
    if (aLen > bLen) return 1;
    return 0;
}

static CGPDFArrayRef k93_pdf_dest_array_from_object(CGPDFObjectRef obj) {
    if (obj == NULL) return NULL;
    CGPDFObjectType type = CGPDFObjectGetType(obj);
    if (type == kCGPDFObjectTypeArray) {
        CGPDFArrayRef arr = NULL;
        if (CGPDFObjectGetValue(obj, kCGPDFObjectTypeArray, &arr)) {
            return arr;
        }
    } else if (type == kCGPDFObjectTypeDictionary) {
        CGPDFDictionaryRef dict = NULL;
        if (CGPDFObjectGetValue(obj, kCGPDFObjectTypeDictionary, &dict) && dict != NULL) {
            CGPDFArrayRef dArr = NULL;
            if (CGPDFDictionaryGetArray(dict, "D", &dArr)) {
                return dArr;
            }
        }
    }
    return NULL;
}

static CGPDFArrayRef k93_pdf_lookup_name_tree(CGPDFDictionaryRef node,
                                              const unsigned char *keyBytes,
                                              size_t keyLen,
                                              int depth) {
    if (node == NULL || keyBytes == NULL || depth > 16) {
        return NULL;
    }

    /* Prune subtree via /Limits [minKey, maxKey] when present */
    CGPDFArrayRef limits = NULL;
    if (CGPDFDictionaryGetArray(node, "Limits", &limits) && limits != NULL && CGPDFArrayGetCount(limits) >= 2) {
        CGPDFStringRef minStr = NULL, maxStr = NULL;
        if (CGPDFArrayGetString(limits, 0, &minStr) && CGPDFArrayGetString(limits, 1, &maxStr) &&
            minStr != NULL && maxStr != NULL) {
            const unsigned char *minB = CGPDFStringGetBytePtr(minStr);
            size_t minL = CGPDFStringGetLength(minStr);
            const unsigned char *maxB = CGPDFStringGetBytePtr(maxStr);
            size_t maxL = CGPDFStringGetLength(maxStr);
            if (minB != NULL && k93_pdf_compare_bytes(keyBytes, keyLen, minB, minL) < 0) {
                return NULL;
            }
            if (maxB != NULL && k93_pdf_compare_bytes(keyBytes, keyLen, maxB, maxL) > 0) {
                return NULL;
            }
        }
    }

    /* Leaf node: /Names [k0, v0, k1, v1, ...] */
    CGPDFArrayRef names = NULL;
    if (CGPDFDictionaryGetArray(node, "Names", &names) && names != NULL) {
        size_t count = CGPDFArrayGetCount(names);
        size_t pairs = count / 2;
        size_t lo = 0, hi = pairs;
        while (lo < hi) {
            size_t mid = lo + ((hi - lo) / 2);
            CGPDFStringRef kStr = NULL;
            if (!CGPDFArrayGetString(names, mid * 2, &kStr) || kStr == NULL) {
                break;
            }
            const unsigned char *kb = CGPDFStringGetBytePtr(kStr);
            size_t kl = CGPDFStringGetLength(kStr);
            int cmp = (kb != NULL) ? k93_pdf_compare_bytes(keyBytes, keyLen, kb, kl) : 1;
            if (cmp == 0) {
                CGPDFObjectRef valObj = NULL;
                if (CGPDFArrayGetObject(names, mid * 2 + 1, &valObj)) {
                    return k93_pdf_dest_array_from_object(valObj);
                }
                return NULL;
            } else if (cmp < 0) {
                hi = mid;
            } else {
                lo = mid + 1;
            }
        }
        /* Linear fallback in case a malformed PDF has unsorted /Names */
        for (size_t i = 0; i + 1 < count; i += 2) {
            CGPDFStringRef kStr = NULL;
            if (CGPDFArrayGetString(names, i, &kStr) && kStr != NULL) {
                const unsigned char *kb = CGPDFStringGetBytePtr(kStr);
                size_t kl = CGPDFStringGetLength(kStr);
                if (kb != NULL && k93_pdf_compare_bytes(keyBytes, keyLen, kb, kl) == 0) {
                    CGPDFObjectRef valObj = NULL;
                    if (CGPDFArrayGetObject(names, i + 1, &valObj)) {
                        return k93_pdf_dest_array_from_object(valObj);
                    }
                }
            }
        }
    }

    /* Intermediate node: /Kids */
    CGPDFArrayRef kids = NULL;
    if (CGPDFDictionaryGetArray(node, "Kids", &kids) && kids != NULL) {
        size_t kidCount = CGPDFArrayGetCount(kids);
        for (size_t i = 0; i < kidCount; i++) {
            CGPDFDictionaryRef kid = NULL;
            if (CGPDFArrayGetDictionary(kids, i, &kid) && kid != NULL) {
                CGPDFArrayRef found = k93_pdf_lookup_name_tree(kid, keyBytes, keyLen, depth + 1);
                if (found != NULL) {
                    return found;
                }
            }
        }
    }
    return NULL;
}

- (CGPDFArrayRef)resolveNamedDestLocked:(const unsigned char *)keyBytes
                                 keyLen:(size_t)keyLen
                             cNameOrNil:(nullable const char *)cName {
    if (_document == NULL) return NULL;
    CGPDFDictionaryRef catalog = CGPDFDocumentGetCatalog(_document);
    if (catalog == NULL) return NULL;

    /* 1. PDF 1.2+ /Names -> /Dests name tree */
    if (keyBytes != NULL && keyLen > 0) {
        CGPDFDictionaryRef namesDict = NULL;
        if (CGPDFDictionaryGetDictionary(catalog, "Names", &namesDict) && namesDict != NULL) {
            CGPDFDictionaryRef destsTree = NULL;
            if (CGPDFDictionaryGetDictionary(namesDict, "Dests", &destsTree) && destsTree != NULL) {
                CGPDFArrayRef found = k93_pdf_lookup_name_tree(destsTree, keyBytes, keyLen, 0);
                if (found != NULL) {
                    return found;
                }
            }
        }
    }

    /* 2. Legacy PDF 1.1 Catalog -> /Dests dictionary */
    CGPDFDictionaryRef legacyDests = NULL;
    if (CGPDFDictionaryGetDictionary(catalog, "Dests", &legacyDests) && legacyDests != NULL) {
        if (cName != NULL && cName[0] != '\0') {
            CGPDFObjectRef obj = NULL;
            if (CGPDFDictionaryGetObject(legacyDests, cName, &obj)) {
                return k93_pdf_dest_array_from_object(obj);
            }
        } else if (keyBytes != NULL && keyLen > 0 && keyLen < 256) {
            char buf[256];
            memcpy(buf, keyBytes, keyLen);
            buf[keyLen] = '\0';
            CGPDFObjectRef obj = NULL;
            if (CGPDFDictionaryGetObject(legacyDests, buf, &obj)) {
                return k93_pdf_dest_array_from_object(obj);
            }
        }
    }
    return NULL;
}

- (CGPDFArrayRef)resolveDestObjectLocked:(CGPDFObjectRef)destObj
                         outDestName:(NSString * _Nullable * _Nullable)outName {
    if (destObj == NULL) return NULL;
    CGPDFObjectType type = CGPDFObjectGetType(destObj);
    if (type == kCGPDFObjectTypeArray) {
        CGPDFArrayRef arr = NULL;
        if (CGPDFObjectGetValue(destObj, kCGPDFObjectTypeArray, &arr)) {
            return arr;
        }
        return NULL;
    }
    if (type == kCGPDFObjectTypeString) {
        CGPDFStringRef pdfStr = NULL;
        if (CGPDFObjectGetValue(destObj, kCGPDFObjectTypeString, &pdfStr) && pdfStr != NULL) {
            if (outName) {
                CFStringRef cf = CGPDFStringCopyTextString(pdfStr);
                if (cf != NULL) {
                    *outName = (__bridge_transfer NSString *)cf;
                }
            }
            const unsigned char *bytes = CGPDFStringGetBytePtr(pdfStr);
            size_t len = CGPDFStringGetLength(pdfStr);
            return [self resolveNamedDestLocked:bytes keyLen:len cNameOrNil:NULL];
        }
        return NULL;
    }
    if (type == kCGPDFObjectTypeName) {
        const char *name = NULL;
        if (CGPDFObjectGetValue(destObj, kCGPDFObjectTypeName, &name) && name != NULL) {
            if (outName) {
                *outName = [NSString stringWithUTF8String:name] ?: @"";
            }
            return [self resolveNamedDestLocked:(const unsigned char *)name keyLen:strlen(name) cNameOrNil:name];
        }
        return NULL;
    }
    return NULL;
}

- (void)extractDestinationAnchorLocked:(CGPDFArrayRef)destArray
                            targetPage:(NSInteger)targetPageIndex
                          outNormPoint:(CGPoint *)outNormPoint
                           outHasPoint:(BOOL *)outHasPoint {
    if (outNormPoint) *outNormPoint = CGPointZero;
    if (outHasPoint) *outHasPoint = NO;
    if (destArray == NULL || targetPageIndex < 0 || targetPageIndex >= _pageCount) {
        return;
    }
    size_t count = CGPDFArrayGetCount(destArray);
    if (count < 2) return;

    const char *fitType = NULL;
    if (!CGPDFArrayGetName(destArray, 1, &fitType) || fitType == NULL) {
        return;
    }

    CGPDFReal rawX = 0.0, rawY = 0.0;
    BOOL hasX = NO, hasY = NO;

    if (strcmp(fitType, "XYZ") == 0 && count >= 4) {
        if (CGPDFArrayGetNumber(destArray, 2, &rawX)) hasX = YES;
        if (CGPDFArrayGetNumber(destArray, 3, &rawY)) hasY = YES;
    } else if ((strcmp(fitType, "FitH") == 0 || strcmp(fitType, "FitBH") == 0) && count >= 3) {
        if (CGPDFArrayGetNumber(destArray, 2, &rawY)) hasY = YES;
    } else if (strcmp(fitType, "FitR") == 0 && count >= 6) {
        if (CGPDFArrayGetNumber(destArray, 2, &rawX)) hasX = YES;
        if (CGPDFArrayGetNumber(destArray, 5, &rawY)) hasY = YES;
    }

    if (!hasX && !hasY) {
        return;
    }

    CGPDFPageRef page = CGPDFDocumentGetPage(_document, (size_t)(targetPageIndex + 1));
    if (page == NULL) return;
    CGRect upright = [self uprightRectForPageLocked:targetPageIndex];
    if (upright.size.width <= 1.0 || upright.size.height <= 1.0) return;

    CGRect rawBox = CGPDFPageGetBoxRect(page, kCGPDFMediaBox);
    if (!hasX) rawX = rawBox.origin.x;
    if (!hasY) rawY = CGRectGetMaxY(rawBox);

    CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, upright, 0, true);
    CGPoint upPt = CGPointApplyAffineTransform(CGPointMake((CGFloat)rawX, (CGFloat)rawY), xform);

    CGFloat nx = fmax(0.0, fmin(1.0, upPt.x / upright.size.width));
    CGFloat ny = fmax(0.0, fmin(1.0, 1.0 - (upPt.y / upright.size.height)));
    if (outNormPoint) *outNormPoint = CGPointMake(nx, ny);
    if (outHasPoint) *outHasPoint = YES;
}

- (NSArray<K93PDFLink *> *)linksForPage:(NSInteger)pageIndex {
    if (_document == NULL || pageIndex < 0 || pageIndex >= _pageCount) {
        return @[];
    }
    NSNumber *key = @(pageIndex);
    __block NSArray<K93PDFLink *> *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        cached = self->_linkCache[key];
    });
    if (cached != nil) {
        return cached;
    }

    __block NSMutableArray<K93PDFLink *> *links = [NSMutableArray array];
    dispatch_sync(_pdfQueue, ^{
        if (self->_document == NULL) return;
        CGPDFPageRef page = CGPDFDocumentGetPage(self->_document, (size_t)(pageIndex + 1));
        if (page == NULL) return;
        CGPDFDictionaryRef pageDict = CGPDFPageGetDictionary(page);
        if (pageDict == NULL) return;

        CGPDFArrayRef annots = NULL;
        if (!CGPDFDictionaryGetArray(pageDict, "Annots", &annots) || annots == NULL) {
            return;
        }

        CGRect upright = [self uprightRectForPageLocked:pageIndex];
        if (upright.size.width <= 1.0 || upright.size.height <= 1.0) {
            return;
        }
        CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, upright, 0, true);
        CFDictionaryRef pageDictMap = [self ensurePageDictMapLocked];

        size_t count = CGPDFArrayGetCount(annots);
        if (count > 512) count = 512;

        for (size_t i = 0; i < count; i++) {
            CGPDFDictionaryRef annot = NULL;
            if (!CGPDFArrayGetDictionary(annots, i, &annot) || annot == NULL) {
                continue;
            }
            const char *subtype = NULL;
            if (!CGPDFDictionaryGetName(annot, "Subtype", &subtype) || subtype == NULL || strcmp(subtype, "Link") != 0) {
                continue;
            }

            CGPDFArrayRef rectArr = NULL;
            if (!CGPDFDictionaryGetArray(annot, "Rect", &rectArr) || rectArr == NULL || CGPDFArrayGetCount(rectArr) < 4) {
                continue;
            }
            CGPDFReal rx0 = 0, ry0 = 0, rx1 = 0, ry1 = 0;
            if (!CGPDFArrayGetNumber(rectArr, 0, &rx0) ||
                !CGPDFArrayGetNumber(rectArr, 1, &ry0) ||
                !CGPDFArrayGetNumber(rectArr, 2, &rx1) ||
                !CGPDFArrayGetNumber(rectArr, 3, &ry1)) {
                continue;
            }
            CGRect rawRect = CGRectStandardize(CGRectMake((CGFloat)rx0, (CGFloat)ry0,
                                                          (CGFloat)(rx1 - rx0), (CGFloat)(ry1 - ry0)));
            if (rawRect.size.width <= 0.5 || rawRect.size.height <= 0.5) {
                continue;
            }

            CGPDFArrayRef destArray = NULL;
            NSString *destName = nil;

            CGPDFObjectRef destObj = NULL;
            if (CGPDFDictionaryGetObject(annot, "Dest", &destObj) && destObj != NULL) {
                destArray = [self resolveDestObjectLocked:destObj outDestName:&destName];
            } else {
                CGPDFDictionaryRef action = NULL;
                if (CGPDFDictionaryGetDictionary(annot, "A", &action) && action != NULL) {
                    const char *actionType = NULL;
                    if (CGPDFDictionaryGetName(action, "S", &actionType) && actionType != NULL &&
                        strcmp(actionType, "GoTo") == 0) {
                        CGPDFObjectRef dObj = NULL;
                        if (CGPDFDictionaryGetObject(action, "D", &dObj) && dObj != NULL) {
                            destArray = [self resolveDestObjectLocked:dObj outDestName:&destName];
                        }
                    }
                }
            }

            if (destArray == NULL) {
                continue;
            }

            NSInteger targetPage = [self resolvePageIndexForDestArray:destArray pageDictMap:pageDictMap];
            if (targetPage < 0 || targetPage >= self->_pageCount) {
                continue;
            }

            CGRect upRect = CGRectStandardize(CGRectApplyAffineTransform(rawRect, xform));
            CGFloat nx = fmax(0.0, fmin(1.0, upRect.origin.x / upright.size.width));
            CGFloat ny = fmax(0.0, fmin(1.0, 1.0 - (CGRectGetMaxY(upRect) / upright.size.height)));
            CGFloat nw = fmax(0.0, fmin(1.0 - nx, upRect.size.width / upright.size.width));
            CGFloat nh = fmax(0.0, fmin(1.0 - ny, upRect.size.height / upright.size.height));
            if (nw <= 0.001 || nh <= 0.001) {
                continue;
            }

            CGPoint targetPt = CGPointZero;
            BOOL hasTargetPt = NO;
            [self extractDestinationAnchorLocked:destArray
                                      targetPage:targetPage
                                    outNormPoint:&targetPt
                                     outHasPoint:&hasTargetPt];

            K93PDFLink *link = [[K93PDFLink alloc] init];
            link.uprightRect = upRect;
            link.normalizedRect = CGRectMake(nx, ny, nw, nh);
            link.targetPageIndex = targetPage;
            link.targetNormalizedPoint = targetPt;
            link.hasTargetPoint = hasTargetPt;
            link.destinationName = destName ?: @"";
            [links addObject:link];
        }
    });

    NSArray<K93PDFLink *> *immutable = [links copy];
    dispatch_sync(_cacheQueue, ^{
        if (self->_linkCache.count > 32) {
            [self->_linkCache removeAllObjects];
        }
        self->_linkCache[key] = immutable;
    });
    return immutable;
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
    CGFloat thumbSX = (CGFloat)thumbW / fullRect.size.width;
    CGFloat thumbSY = (CGFloat)thumbH / fullRect.size.height;
    CGContextScaleCTM(ctx, thumbSX, thumbSY);
    CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, fullRect, 0, true);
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
        K93CropRectD resD = k93_crop_resolve_manual_rect((int)pageIndex, (int)cropMode, oddN, evenN, fullD, 0);
        if (resD.w <= 0.5 || resD.h <= 0.5) {
            return fullRect;
        }
        return CGRectMake((CGFloat)resD.x, (CGFloat)resD.y, (CGFloat)resD.w, (CGFloat)resD.h);
    }
    return [self autoCropBoxForPage:pageIndex mode:cropMode];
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
                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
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

    /*
     * Map PDF page into 1:1 fullUpright via CGPDFPageGetDrawingTransform (which never scales up
     * past 1.0x on iOS CoreGraphics), then apply explicit scale & crop offset so tight manual
     * and auto crops fill the full target viewport cleanly.
     */
    CGContextSaveGState(ctx);
    CGContextScaleCTM(ctx, sx, sy);
    CGContextTranslateCTM(ctx, -cropRect.origin.x, -cropRect.origin.y);
    CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, fullUpright, 0, true);
    CGContextConcatCTM(ctx, xform);
    CGContextDrawPDFPage(ctx, page);
    CGContextRestoreGState(ctx);

    [K93ScanEnhancer enhancePixels:rgba
                             width:(size_t)w
                            height:(size_t)h
                       bytesPerRow:bytesPerRow
                            layout:K93PixelLayoutRGBA
                            config:enhanceConfig];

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

- (UIImage *)renderPageLocked:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                   targetSize:(CGSize)targetSize
                        scale:(CGFloat)scale
                        theme:(K93ThemeMode)theme
                  outByteCost:(NSUInteger *)outByteCost {
    return [self renderPageLocked:pageIndex
                         cropRect:cropRect
                       targetSize:targetSize
                            scale:scale
                    enhanceConfig:K93ScanEnhanceConfigDefault(theme)
                      outByteCost:outByteCost];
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
    return [self renderUnderlayForPage:pageIndex
                              cropRect:cropRect
                            targetSize:targetSize
                         enhanceConfig:K93ScanEnhanceConfigDefault(theme)];
}

- (nullable UIImage *)renderUnderlayForPage:(NSInteger)pageIndex
                                   cropRect:(CGRect)cropRect
                                 targetSize:(CGSize)targetSize
                              enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig {
    if (pageIndex < 0 || pageIndex >= _pageCount) return nil;
    __block UIImage *img = nil;
    dispatch_sync(_pdfQueue, ^{
        img = [self renderPageLocked:pageIndex
                            cropRect:cropRect
                          targetSize:targetSize
                               scale:1.0
                       enhanceConfig:enhanceConfig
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
    return [self drawPage:pageIndex
                 cropRect:cropRect
                 inBounds:viewBounds
                inContext:ctx
            enhanceConfig:K93ScanEnhanceConfigDefault(theme)
              cancelCheck:cancelCheck];
}

- (BOOL)drawPage:(NSInteger)pageIndex
        cropRect:(CGRect)cropRect
        inBounds:(CGRect)viewBounds
       inContext:(CGContextRef)ctx
   enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig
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

        BOOL needsScan = K93ScanEnhanceConfigHasScanAdjustments(enhanceConfig);
        BOOL hasDirectBitmap = (CGBitmapContextGetData(ctx) != NULL &&
                                CGBitmapContextGetBitsPerComponent(ctx) == 8 &&
                                CGBitmapContextGetBitsPerPixel(ctx) == 32);

        if (needsScan && !hasDirectBitmap) {
            /* Non-bitmap CGContext with scan enhancement: rasterize clipped tile <= 512x512, apply vImage, draw */
            CGRect clipBox = CGContextGetClipBoundingBox(ctx);
            CGRect drawRect = CGRectIntersection(clipBox, viewBounds);
            if (!CGRectIsEmpty(drawRect) && drawRect.size.width >= 0.5 && drawRect.size.height >= 0.5) {
                CGAffineTransform ctm = CGContextGetCTM(ctx);
                CGFloat scaleX = hypot(ctm.a, ctm.b);
                CGFloat scaleY = hypot(ctm.c, ctm.d);
                if (scaleX < 0.1) scaleX = 1.0;
                if (scaleY < 0.1) scaleY = 1.0;

                size_t tw = (size_t)MAX(1, MIN(512, (NSInteger)llround(drawRect.size.width * scaleX)));
                size_t th = (size_t)MAX(1, MIN(512, (NSInteger)llround(drawRect.size.height * scaleY)));
                size_t bpr = tw * 4U;
                uint8_t *tileRGBA = (uint8_t *)malloc(bpr * th);
                if (tileRGBA != NULL) {
                    memset(tileRGBA, 255, bpr * th);
                    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
                    CGBitmapInfo binfo = (CGBitmapInfo)(kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                    CGContextRef tctx = CGBitmapContextCreate(tileRGBA, tw, th, 8, bpr, rgb, binfo);
                    CGColorSpaceRelease(rgb);
                    if (tctx != NULL) {
                        CGContextSetInterpolationQuality(tctx, kCGInterpolationHigh);
                        CGFloat tileSX = (CGFloat)tw / drawRect.size.width;
                        CGFloat tileSY = (CGFloat)th / drawRect.size.height;
                        CGContextTranslateCTM(tctx, 0.0, (CGFloat)th);
                        CGContextScaleCTM(tctx, tileSX, -tileSY);
                        CGContextTranslateCTM(tctx, -drawRect.origin.x, -drawRect.origin.y);

                        CGFloat sx = viewBounds.size.width / effectiveCrop.size.width;
                        CGFloat sy = viewBounds.size.height / effectiveCrop.size.height;
                        CGContextTranslateCTM(tctx, viewBounds.origin.x, viewBounds.origin.y + viewBounds.size.height);
                        CGContextScaleCTM(tctx, 1.0, -1.0);
                        CGContextScaleCTM(tctx, sx, sy);
                        CGContextTranslateCTM(tctx, -effectiveCrop.origin.x, -effectiveCrop.origin.y);
                        CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, fullUpright, 0, true);
                        CGContextConcatCTM(tctx, xform);
                        CGContextDrawPDFPage(tctx, page);

                        [K93ScanEnhancer enhancePixels:tileRGBA
                                                 width:tw
                                                height:th
                                           bytesPerRow:bpr
                                                layout:K93PixelLayoutRGBA
                                                config:enhanceConfig];

                        CGImageRef tileImg = CGBitmapContextCreateImage(tctx);
                        CGContextRelease(tctx);
                        if (tileImg != NULL) {
                            CGContextSaveGState(ctx);
                            CGContextClipToRect(ctx, viewBounds);
                            CGContextTranslateCTM(ctx, drawRect.origin.x, drawRect.origin.y + drawRect.size.height);
                            CGContextScaleCTM(ctx, 1.0, -1.0);
                            CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, drawRect.size.width, drawRect.size.height), tileImg);
                            CGContextRestoreGState(ctx);
                            CGImageRelease(tileImg);
                            free(tileRGBA);
                            CGPDFPageRelease(page);
                            didDraw = YES;
                            return;
                        }
                    }
                    free(tileRGBA);
                }
            }
        }

        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx, viewBounds);

        /* 1. Fill opaque white paper across clipped tile so PDF + LUT/blend operate on alpha=1.0 */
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

        /* Explicit scale + crop offset before 1:1 upright page transform (CGPDFPageGetDrawingTransform caps at 1x) */
        CGContextScaleCTM(ctx, sx, sy);
        CGContextTranslateCTM(ctx, -effectiveCrop.origin.x, -effectiveCrop.origin.y);
        CGAffineTransform xform = CGPDFPageGetDrawingTransform(page, kCGPDFMediaBox, fullUpright, 0, true);
        CGContextConcatCTM(ctx, xform);

        CGContextDrawPDFPage(ctx, page);
        CGContextRestoreGState(ctx);

        /* 3. Apply combined vImage scan enhancement + Theme LUT directly in-place (or CG blend fallback) */
        if (!K93ScanEnhanceConfigIsNoOp(enhanceConfig)) {
            if (!hasDirectBitmap || ![K93ScanEnhancer enhanceBitmapContext:ctx config:enhanceConfig]) {
                [K93ScanEnhancer applyThemeFallbackToContext:ctx rect:viewBounds theme:enhanceConfig.themeMode];
            }
        }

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

static BOOL K93PDFNormCropsMatch(K93PDFCropMode cropMode,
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
    dispatch_sync(_cacheQueue, ^{
        self->_preheatGeneration++;
    });
}

- (void)invalidatePreheatCache {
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
                K93PDFNormCropsMatch(cropMode, e.oddNormCrop, e.evenNormCrop, oddNormCrop, evenNormCrop) &&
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
    if (!image || pageIndex < 0 || pageIndex >= _pageCount ||
        viewportSize.width < 1.0 || viewportSize.height < 1.0) {
        return;
    }
    K93PDFPreheatEntry *entry = [[K93PDFPreheatEntry alloc] init];
    entry.pageIndex = pageIndex;
    entry.viewportW = (NSInteger)llround(viewportSize.width);
    entry.viewportH = (NSInteger)llround(viewportSize.height);
    entry.cropMode = cropMode;
    entry.oddNormCrop = oddNormCrop;
    entry.evenNormCrop = evenNormCrop;
    entry.enhanceConfig = enhanceConfig;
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

        /* Evict anything outside {page-1, page+1} or mismatched viewport/cropMode/enhanceConfig */
        for (NSInteger i = (NSInteger)self->_preheatCache.count - 1; i >= 0; i--) {
            K93PDFPreheatEntry *e = self->_preheatCache[(NSUInteger)i];
            BOOL isNeighbor = ((nextPage >= 0 && e.pageIndex == nextPage) ||
                               (prevPage >= 0 && e.pageIndex == prevPage));
            BOOL matchesParams = (labs(e.viewportW - vw) <= 1 &&
                                  labs(e.viewportH - vh) <= 1 &&
                                  e.cropMode == cropMode &&
                                  K93PDFNormCropsMatch(cropMode, e.oddNormCrop, e.evenNormCrop, oddNormCrop, evenNormCrop) &&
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
                K93PDFDocument *strongSelf = weakSelf;
                if (!strongSelf || ![strongSelf isGenerationCurrent:gen]) {
                    return;
                }
                NSInteger targetPage = targets[i];

                __block CGRect cropRect = CGRectZero;
                __block BOOL cancelled = NO;
                if (cropMode == K93PDFCropModeManual || cropMode == K93PDFCropModeManualOddEven) {
                    cropRect = [strongSelf cropRectForPage:targetPage
                                                      mode:cropMode
                                               oddNormCrop:oddNormCrop
                                              evenNormCrop:evenNormCrop];
                } else {
                    dispatch_sync(strongSelf->_pdfQueue, ^{
                        if (![strongSelf isGenerationCurrent:gen]) {
                            cancelled = YES;
                            return;
                        }
                        cropRect = [strongSelf autoCropBoxForPageLocked:targetPage mode:cropMode];
                    });
                }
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
                                         enhanceConfig:enhanceConfig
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
                entry.oddNormCrop = oddNormCrop;
                entry.evenNormCrop = evenNormCrop;
                entry.enhanceConfig = enhanceConfig;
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
