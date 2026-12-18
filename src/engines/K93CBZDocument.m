#define MINIZ_NO_ZLIB_COMPATIBLE_NAMES
#import "K93CBZDocument.h"
#import "K93NaturalCompare.h"
#import "K93XMLHelpers.h"
#import "miniz.h"

#import <ImageIO/ImageIO.h>
#import <ctype.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

static const CGFloat    kK93CBZMaxPixelDim   = 2048.0;
static const NSUInteger kK93CBZMaxCacheBytes = 20 * 1024 * 1024; /* Strict < 20 MB budget */

@interface K93CBZEntry : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) mz_uint zipIndex;
@end

@implementation K93CBZEntry
@end

@interface K93CBZDocument () {
    mz_zip_archive _zip;
    BOOL _zipOpen;
    dispatch_queue_t _zipQueue;
    dispatch_queue_t _cacheQueue;
    NSString *_cachedKey;
    UIImage *_cachedImage;
}
@property (nonatomic, readwrite, copy) NSString *filePath;
@property (nonatomic, readwrite) NSInteger pageCount;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *entryNames;
@property (nonatomic, strong) NSArray<K93CBZEntry *> *entries;
@end

@implementation K93CBZDocument

- (instancetype)initWithFilePath:(NSString *)filePath {
    self = [super init];
    if (!self) return nil;

    if (filePath.length == 0) return nil;

    memset(&_zip, 0, sizeof(_zip));
    if (!mz_zip_reader_init_file(&_zip, filePath.UTF8String, 0)) {
        return nil;
    }
    _zipOpen = YES;
    _filePath = [filePath copy];
    _zipQueue = dispatch_queue_create("org.olekkut.k93reader.cbz", DISPATCH_QUEUE_SERIAL);
    _cacheQueue = dispatch_queue_create("org.olekkut.k93reader.cbz.cache", DISPATCH_QUEUE_SERIAL);

    mz_uint numFiles = mz_zip_reader_get_num_files(&_zip);
    NSMutableArray<K93CBZEntry *> *found = [NSMutableArray array];
    mz_zip_archive_file_stat st;

    for (mz_uint i = 0; i < numFiles; i++) {
        if (!mz_zip_reader_file_stat(&_zip, i, &st)) continue;
        if (st.m_is_directory) continue;
        if (!k93_is_cbz_image_filename(st.m_filename)) continue;

        NSString *name = [NSString stringWithUTF8String:st.m_filename];
        if (name == nil) {
            name = [NSString stringWithCString:st.m_filename encoding:NSISOLatin1StringEncoding];
        }
        if (name.length == 0) continue;

        K93CBZEntry *entry = [[K93CBZEntry alloc] init];
        entry.name = name;
        entry.zipIndex = i;
        [found addObject:entry];
    }

    /* Natural numeric sort: page2.jpg < page10.jpg */
    [found sortUsingComparator:^NSComparisonResult(K93CBZEntry *a, K93CBZEntry *b) {
        int cmp = k93_natural_compare_ci(a.name.UTF8String, b.name.UTF8String);
        if (cmp < 0) return NSOrderedAscending;
        if (cmp > 0) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    _entries = [found copy];
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:_entries.count];
    for (K93CBZEntry *e in _entries) {
        [names addObject:e.name];
    }
    _entryNames = [names copy];
    _pageCount = (NSInteger)_entries.count;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryWarning:)
                                                 name:UIApplicationDidReceiveMemoryWarningNotification
                                               object:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_zipOpen) {
        mz_zip_reader_end(&_zip);
        _zipOpen = NO;
    }
}

- (void)handleMemoryWarning:(NSNotification *)note {
    (void)note;
    [self clearCache];
}

- (void)clearCache {
    dispatch_sync(_cacheQueue, ^{
        self->_cachedKey = nil;
        self->_cachedImage = nil;
    });
}

- (NSData *)rawImageDataForPageLocked:(NSInteger)pageIndex {
    if (!_zipOpen || pageIndex < 0 || pageIndex >= _pageCount) {
        return nil;
    }
    K93CBZEntry *entry = _entries[(NSUInteger)pageIndex];
    mz_zip_archive_file_stat fstat;
    if (!mz_zip_reader_file_stat(&_zip, entry.zipIndex, &fstat) ||
        fstat.m_uncomp_size == 0 ||
        fstat.m_uncomp_size > (32ULL * 1024ULL * 1024ULL)) {
        return nil;
    }
    size_t uncompSize = 0;
    void *ptr = mz_zip_reader_extract_to_heap(&_zip, entry.zipIndex, &uncompSize, 0);
    if (ptr == NULL || uncompSize == 0) {
        if (ptr) mz_free(ptr);
        return nil;
    }
    NSData *data = [NSData dataWithBytes:ptr length:uncompSize];
    mz_free(ptr);
    return data;
}

- (NSData *)rawImageDataForPage:(NSInteger)pageIndex {
    __block NSData *data = nil;
    dispatch_sync(_zipQueue, ^{
        data = [self rawImageDataForPageLocked:pageIndex];
    });
    return data;
}

#pragma mark - ImageIO Downsampling + Smart Auto-Crop

static CGImageRef K93AutoCropCGImage(CGImageRef cgImage) {
    if (cgImage == NULL) return NULL;
    size_t imgW = CGImageGetWidth(cgImage);
    size_t imgH = CGImageGetHeight(cgImage);
    if (imgW < 40 || imgH < 40) return NULL;

    /* Fast small grayscale scan <= 160px wide (~35 KB RAM) */
    size_t scanW = (imgW > 160) ? 160 : imgW;
    size_t scanH = (size_t)llround(((double)imgH / (double)imgW) * (double)scanW);
    if (scanH < 24) scanH = 24;
    if (scanH > 320) scanH = 320;

    uint8_t *grayBuf = (uint8_t *)malloc(scanW * scanH);
    if (grayBuf == NULL) return NULL;
    memset(grayBuf, 255, scanW * scanH);

    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(grayBuf, scanW, scanH, 8, scanW, gray, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(gray);
    if (ctx == NULL) {
        free(grayBuf);
        return NULL;
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)scanW, (CGFloat)scanH), cgImage);
    CGContextRelease(ctx);

    /* Sample 4 corners to detect border intensity (white or black manga border) */
    int c0 = grayBuf[scanW + 1];
    int c1 = grayBuf[scanW + (scanW - 2)];
    int c2 = grayBuf[(scanH - 2) * scanW + 1];
    int c3 = grayBuf[(scanH - 2) * scanW + (scanW - 2)];
    int borderVal = (c0 + c1 + c2 + c3) / 4;

    /* Only auto-crop if corners are fairly uniform near-white (>= 230) or near-black (<= 25) */
    BOOL isUniformWhite = (borderVal >= 230 && c0 >= 220 && c1 >= 220 && c2 >= 220 && c3 >= 220);
    BOOL isUniformBlack = (borderVal <= 25 && c0 <= 35 && c1 <= 35 && c2 <= 35 && c3 <= 35);
    if (!isUniformWhite && !isUniformBlack) {
        free(grayBuf);
        return NULL;
    }

    size_t minX = scanW, maxX = 0;
    size_t minY = scanH, maxY = 0;
    BOOL found = NO;

    for (size_t y = 1; y < scanH - 1; y++) {
        const uint8_t *row = grayBuf + y * scanW;
        for (size_t x = 1; x < scanW - 1; x++) {
            BOOL isContent = isUniformWhite ? (row[x] < 238) : (row[x] > 20);
            if (isContent) {
                found = YES;
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
            }
        }
    }
    free(grayBuf);

    if (!found || maxX <= minX || maxY <= minY) {
        return NULL;
    }

    /* Map top-down bitmap coords directly to CGImageCreateWithImageInRect (also top-left origin!) */
    CGFloat x0 = floor(((CGFloat)minX / (CGFloat)scanW) * (CGFloat)imgW);
    CGFloat x1 = ceil(((CGFloat)(maxX + 1) / (CGFloat)scanW) * (CGFloat)imgW);
    CGFloat y0 = floor(((CGFloat)minY / (CGFloat)scanH) * (CGFloat)imgH);
    CGFloat y1 = ceil(((CGFloat)(maxY + 1) / (CGFloat)scanH) * (CGFloat)imgH);

    /* Breathing margin ~1.5% */
    CGFloat padX = (CGFloat)imgW * 0.015;
    CGFloat padY = (CGFloat)imgH * 0.015;
    x0 = fmax(0.0, x0 - padX);
    x1 = fmin((CGFloat)imgW, x1 + padX);
    y0 = fmax(0.0, y0 - padY);
    y1 = fmin((CGFloat)imgH, y1 + padY);

    CGFloat cw = x1 - x0;
    CGFloat ch = y1 - y0;

    /* Skip trivial < 2% crop or degenerate tiny crop */
    if (cw < (CGFloat)imgW * 0.25 || ch < (CGFloat)imgH * 0.25) return NULL;
    if (cw > (CGFloat)imgW * 0.98 && ch > (CGFloat)imgH * 0.98) return NULL;

    CGRect cropRect = CGRectMake(x0, y0, cw, ch);
    return CGImageCreateWithImageInRect(cgImage, cropRect);
}

- (UIImage *)decodePageData:(NSData *)data
            targetPixelSize:(CGSize)targetPixelSize
                   autoCrop:(BOOL)autoCrop {
    if (data.length == 0) return nil;

    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (src == NULL) return nil;

    CGFloat maxDim = (CGFloat)fmax(targetPixelSize.width, targetPixelSize.height);
    if (maxDim < 64.0) maxDim = 1024.0;
    if (maxDim > kK93CBZMaxPixelDim) maxDim = kK93CBZMaxPixelDim;

    /* Never decode raw 20 MP image into 512 MB RAM: downsample directly via ImageIO */
    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @((NSInteger)ceil(maxDim))
    };

    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (cgImg == NULL) return nil;

    if (autoCrop) {
        CGImageRef cropped = K93AutoCropCGImage(cgImg);
        if (cropped != NULL) {
            CGImageRelease(cgImg);
            cgImg = cropped;
        }
    }

    UIImage *image = [UIImage imageWithCGImage:cgImg];
    CGImageRelease(cgImg);
    return image;
}

- (NSString *)cacheKeyForPage:(NSInteger)pageIndex
              targetPixelSize:(CGSize)targetPixelSize
                     autoCrop:(BOOL)autoCrop {
    return [NSString stringWithFormat:@"%ld|%dx%d|%d",
            (long)pageIndex,
            (int)round(targetPixelSize.width),
            (int)round(targetPixelSize.height),
            autoCrop ? 1 : 0];
}

- (UIImage *)imageForPage:(NSInteger)pageIndex
          targetPixelSize:(CGSize)targetPixelSize
                 autoCrop:(BOOL)autoCrop {
    if (pageIndex < 0 || pageIndex >= _pageCount) return nil;

    NSString *key = [self cacheKeyForPage:pageIndex targetPixelSize:targetPixelSize autoCrop:autoCrop];
    __block UIImage *cached = nil;
    dispatch_sync(_cacheQueue, ^{
        if ([self->_cachedKey isEqualToString:key]) {
            cached = self->_cachedImage;
        }
    });
    if (cached != nil) {
        return cached;
    }

    NSData *raw = [self rawImageDataForPage:pageIndex];
    return [self decodePageData:raw targetPixelSize:targetPixelSize autoCrop:autoCrop];
}

- (UIImage *)fullResImageForPage:(NSInteger)pageIndex
                 targetPixelSize:(CGSize)targetPixelSize
                    maxDimension:(CGFloat)maxDimension
                        autoCrop:(BOOL)autoCrop {
    if (pageIndex < 0 || pageIndex >= _pageCount) return nil;

    NSData *raw = [self rawImageDataForPage:pageIndex];
    if (raw.length == 0) return nil;

    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)raw, NULL);
    if (src == NULL) return nil;

    CGFloat hardCap = (maxDimension >= 256.0) ? fmin(maxDimension, 2560.0) : 2560.0;
    CGFloat desired = (CGFloat)fmax(targetPixelSize.width, targetPixelSize.height);
    if (desired < 256.0) desired = hardCap;
    if (desired > hardCap) desired = hardCap;

    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
    if (props != NULL) {
        NSNumber *wNum = (__bridge NSNumber *)CFDictionaryGetValue(props, kCGImagePropertyPixelWidth);
        NSNumber *hNum = (__bridge NSNumber *)CFDictionaryGetValue(props, kCGImagePropertyPixelHeight);
        double nativeW = wNum ? wNum.doubleValue : 0.0;
        double nativeH = hNum ? hNum.doubleValue : 0.0;
        CFRelease(props);

        if (nativeW > 1.0 && nativeH > 1.0) {
            double nativeMax = fmax(nativeW, nativeH);
            if ((double)desired > nativeMax) {
                desired = (CGFloat)nativeMax;
            }
            /* Enforce strict decoded RGBA memory cap for 512 MB iPad 2 */
            double aspect = nativeW / nativeH;
            double estW = (nativeW >= nativeH) ? (double)desired : (double)desired * aspect;
            double estH = (nativeW >= nativeH) ? (double)desired / fmax(0.05, aspect) : (double)desired;
            double pixelBudget = (hardCap <= 1700.0) ? 2500000.0 : 4500000.0;
            if (estW * estH > pixelBudget) {
                double shrink = sqrt(pixelBudget / (estW * estH));
                desired = (CGFloat)floor((double)desired * shrink);
            }
        }
    }

    if (desired < 128.0) desired = 128.0;

    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @((NSInteger)ceil(desired))
    };

    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (cgImg == NULL) return nil;

    if (autoCrop) {
        CGImageRef cropped = K93AutoCropCGImage(cgImg);
        if (cropped != NULL) {
            CGImageRelease(cgImg);
            cgImg = cropped;
        }
    }

    UIImage *image = [UIImage imageWithCGImage:cgImg];
    CGImageRelease(cgImg);
    return image;
}

- (void)predecodePageAsync:(NSInteger)pageIndex
           targetPixelSize:(CGSize)targetPixelSize
                  autoCrop:(BOOL)autoCrop {
    if (pageIndex < 0 || pageIndex >= _pageCount) return;

    NSString *key = [self cacheKeyForPage:pageIndex targetPixelSize:targetPixelSize autoCrop:autoCrop];
    __block BOOL alreadyCached = NO;
    dispatch_sync(_cacheQueue, ^{
        alreadyCached = [self->_cachedKey isEqualToString:key];
    });
    if (alreadyCached) return;

    __weak typeof(self) weakSelf = self;
    dispatch_async(_zipQueue, ^{
        K93CBZDocument *strongSelf = weakSelf;
        if (!strongSelf) return;

        @autoreleasepool {
            NSData *raw = [strongSelf rawImageDataForPageLocked:pageIndex];
            UIImage *img = [strongSelf decodePageData:raw targetPixelSize:targetPixelSize autoCrop:autoCrop];
            if (img == nil) return;

            NSUInteger bytes = (NSUInteger)(img.size.width * img.scale * img.size.height * img.scale * 4.0);
            if (bytes <= kK93CBZMaxCacheBytes) {
                dispatch_sync(strongSelf->_cacheQueue, ^{
                    strongSelf->_cachedKey = key;
                    strongSelf->_cachedImage = img;
                });
            }
        }
    });
}

- (UIImage *)thumbnailForCoverSize:(CGSize)size {
    if (_pageCount <= 0) return nil;
    CGSize target = (size.width > 10 && size.height > 10) ? size : CGSizeMake(240.0, 340.0);
    return [self imageForPage:0 targetPixelSize:target autoCrop:NO];
}

@end

#pragma mark - ComicInfo.xml Series Metadata Extraction

static NSString *K93ComicInfoExtractTagValue(const char *xml, size_t len, const char *tagName) {
    if (xml == NULL || len == 0 || tagName == NULL) return nil;
    size_t tlen = strlen(tagName);
    size_t i = 0;
    while (i + tlen + 2 < len) {
        if (xml[i] == '<' && xml[i + 1] != '/' && xml[i + 1] != '?' && xml[i + 1] != '!') {
            size_t s = i + 1;
            if (s + tlen < len && strncasecmp(xml + s, tagName, tlen) == 0 &&
                (xml[s + tlen] == '>' || isspace((unsigned char)xml[s + tlen]) || xml[s + tlen] == '/')) {
                size_t gt = s + tlen;
                while (gt < len && xml[gt] != '>') gt++;
                if (gt >= len) break;
                if (gt > 0 && xml[gt - 1] == '/') {
                    i = gt + 1;
                    continue;
                }
                size_t contentStart = gt + 1;
                size_t j = contentStart;
                while (j + tlen + 3 <= len) {
                    if (xml[j] == '<' && xml[j + 1] == '/' &&
                        strncasecmp(xml + j + 2, tagName, tlen) == 0 &&
                        (xml[j + 2 + tlen] == '>' || isspace((unsigned char)xml[j + 2 + tlen]))) {
                        size_t outLen = 0;
                        char *dec = k93_decode_html_entities_alloc(xml + contentStart, j - contentStart, &outLen);
                        if (dec == NULL) return nil;
                        NSString *val = [[NSString alloc] initWithBytesNoCopy:dec
                                                                       length:outLen
                                                                     encoding:NSUTF8StringEncoding
                                                                 freeWhenDone:YES];
                        if (val == nil) {
                            free(dec);
                            return nil;
                        }
                        NSString *trimmed = [val stringByTrimmingCharactersInSet:
                                             [NSCharacterSet whitespaceAndNewlineCharacterSet]];
                        return trimmed.length > 0 ? trimmed : nil;
                    }
                    j++;
                }
                return nil;
            }
        }
        i++;
    }
    return nil;
}

NSDictionary<NSString *, id> *K93CBZExtractComicInfoMetadata(NSString *filePath) {
    if (filePath.length == 0) return @{};

    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_reader_init_file(&zip, filePath.UTF8String, 0)) {
        return @{};
    }

    int comicInfoIdx = -1;
    mz_uint numFiles = mz_zip_reader_get_num_files(&zip);
    mz_zip_archive_file_stat st;
    for (mz_uint i = 0; i < numFiles; i++) {
        if (!mz_zip_reader_file_stat(&zip, i, &st)) continue;
        if (st.m_is_directory) continue;
        const char *base = strrchr(st.m_filename, '/');
        base = base ? (base + 1) : st.m_filename;
        if (strcasecmp(base, "ComicInfo.xml") == 0) {
            comicInfoIdx = (int)i;
            break;
        }
    }

    if (comicInfoIdx < 0) {
        mz_zip_reader_end(&zip);
        return @{};
    }

    size_t uncompSize = 0;
    void *ptr = mz_zip_reader_extract_to_heap(&zip, (mz_uint)comicInfoIdx, &uncompSize, 0);
    mz_zip_reader_end(&zip);
    if (ptr == NULL || uncompSize == 0 || uncompSize > 512 * 1024) {
        if (ptr) mz_free(ptr);
        return @{};
    }

    const char *xml = (const char *)ptr;
    NSMutableDictionary<NSString *, id> *meta = [NSMutableDictionary dictionary];
    NSString *title  = K93ComicInfoExtractTagValue(xml, uncompSize, "Title");
    NSString *writer = K93ComicInfoExtractTagValue(xml, uncompSize, "Writer");
    NSString *series = K93ComicInfoExtractTagValue(xml, uncompSize, "Series");
    NSString *number = K93ComicInfoExtractTagValue(xml, uncompSize, "Number");
    NSString *volume = K93ComicInfoExtractTagValue(xml, uncompSize, "Volume");
    mz_free(ptr);

    if (title.length > 0) meta[@"title"] = title;
    if (writer.length > 0) meta[@"author"] = writer;
    if (series.length > 0) meta[@"seriesName"] = series;
    double idxVal = 0.0;
    if (number.length > 0) idxVal = [number doubleValue];
    if (idxVal <= 0.0 && volume.length > 0) idxVal = [volume doubleValue];
    if (idxVal > 0.0) meta[@"seriesIndex"] = @(idxVal);

    return meta;
}
