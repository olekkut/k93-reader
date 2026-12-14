#import "K93SelfTest.h"

#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <sys/resource.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <signal.h>
#import <sqlite3.h>
#import <unistd.h>

#import "K93BookModel.h"
#import "K93ModuleRegistry.h"
#import "K93SQLiteSchema.h"
#import "K93Database.h"
#import "K93LibraryManager.h"
#import "K93AudiobookDocument.h"
#import "K93EPUBParser.h"
#import "K93FB2Parser.h"
#import "K93MOBIParser.h"
#import "K93RTFParser.h"
#import "K93HTMLParser.h"
#import "K93DOCXParser.h"
#import "K93MarkupParser.h"
#import "K93CoreTextPaginator.h"
#import "K93PDFDocument.h"
#import "K93TiledPDFView.h"
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
#import "K93DjVuDocument.h"
#endif
#import "K93CBZDocument.h"
#import "K93PartialMD5.h"
#import "K93Theme.h"
#import "K93WiFiServer.h"
#import "K93HTTPClient.h"
#import "K93KoSyncClient.h"
#import "K93OPDSClient.h"
#import "K93DictionaryService.h"

static volatile sig_atomic_t gK93StopServerFlag = 0;

static void k93_handle_stop_signal(int sig) {
    (void)sig;
    gK93StopServerFlag = 1;
}

static NSData *k93_loopback_http_exchange(uint16_t port, NSData *requestData) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return nil;

    struct timeval tv;
    tv.tv_sec = 5;
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return nil;
    }

    const uint8_t *ptr = (const uint8_t *)requestData.bytes;
    size_t rem = requestData.length;
    while (rem > 0) {
        ssize_t n = send(fd, ptr, rem, 0);
        if (n <= 0) {
            close(fd);
            return nil;
        }
        ptr += n;
        rem -= (size_t)n;
    }

    NSMutableData *resp = [NSMutableData data];
    uint8_t buf[8192];
    for (;;) {
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n <= 0) break;
        [resp appendBytes:buf length:(size_t)n];
    }
    close(fd);
    return resp;
}

static BOOL k93_split_http_response(NSData *resp, NSString **outHeader, NSData **outBody) {
    if (!resp || resp.length < 4) return NO;
    const uint8_t *bytes = (const uint8_t *)resp.bytes;
    for (NSUInteger i = 0; i + 3 < resp.length; i++) {
        if (bytes[i] == '\r' && bytes[i + 1] == '\n' &&
            bytes[i + 2] == '\r' && bytes[i + 3] == '\n') {
            if (outHeader) {
                *outHeader = [[NSString alloc] initWithBytes:bytes length:i encoding:NSUTF8StringEncoding];
            }
            if (outBody) {
                NSUInteger bodyStart = i + 4;
                *outBody = [resp subdataWithRange:NSMakeRange(bodyStart, resp.length - bodyStart)];
            }
            return YES;
        }
    }
    return NO;
}

static NSInteger k93_loopback_http_request(uint16_t port,
                                           NSString *method,
                                           NSString *path,
                                           NSDictionary<NSString *, NSString *> *headers,
                                           NSData *body,
                                           NSString **outBodyStr) {
    if (outBodyStr) *outBodyStr = @"";
    NSMutableString *reqHdr = [NSMutableString stringWithFormat:
                               @"%@ %@ HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n",
                               method, path, (unsigned)port];
    for (NSString *k in headers) {
        [reqHdr appendFormat:@"%@: %@\r\n", k, headers[k]];
    }
    if (body.length > 0) {
        [reqHdr appendFormat:@"Content-Length: %lu\r\n", (unsigned long)body.length];
    }
    [reqHdr appendString:@"\r\n"];

    NSMutableData *reqData = [NSMutableData dataWithData:[reqHdr dataUsingEncoding:NSUTF8StringEncoding]];
    if (body.length > 0) {
        [reqData appendData:body];
    }

    NSData *resp = k93_loopback_http_exchange(port, reqData);
    NSString *hdr = nil;
    NSData *respBody = nil;
    if (!k93_split_http_response(resp, &hdr, &respBody) || hdr.length == 0) {
        return -1;
    }
    if (outBodyStr && respBody) {
        *outBodyStr = [[NSString alloc] initWithData:respBody encoding:NSUTF8StringEncoding] ?: @"";
    }
    NSRange eol = [hdr rangeOfString:@"\r\n"];
    NSString *statusLine = (eol.location != NSNotFound) ? [hdr substringToIndex:eol.location] : hdr;
    NSArray<NSString *> *parts = [statusLine componentsSeparatedByString:@" "];
    if (parts.count < 2) return -1;
    return [parts[1] integerValue];
}

static BOOL k93_wait_on_main_runloop(BOOL (^isDone)(void), NSTimeInterval timeoutSeconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeoutSeconds];
    while (!isDone() && [deadline timeIntervalSinceNow] > 0.0) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
    }
    return isDone();
}

static BOOL k93_sample_image_corner_luma(UIImage *img, double *outLuma) {
    if (!img || !img.CGImage) return NO;
    CGImageRef cg = img.CGImage;
    size_t w = CGImageGetWidth(cg);
    size_t h = CGImageGetHeight(cg);
    if (w < 4 || h < 4) return NO;

    uint8_t px[4] = {0, 0, 0, 0};
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, 1, 1, 8, 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return NO;

    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), cg);
    CGContextRelease(ctx);

    if (outLuma) {
        *outLuma = (0.299 * px[0] + 0.587 * px[1] + 0.114 * px[2]) / 255.0;
    }
    return YES;
}

static void k93_query_rss_bytes(uint64_t *outCurrent, uint64_t *outMachPeak, uint64_t *outRusagePeak) {
    if (outCurrent) *outCurrent = 0;
    if (outMachPeak) *outMachPeak = 0;
    if (outRusagePeak) *outRusagePeak = 0;

    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        if (outCurrent) *outCurrent = (uint64_t)info.resident_size;
        if (outMachPeak) *outMachPeak = (uint64_t)info.resident_size_max;
    }

    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
        /* On Darwin/iOS, ru_maxrss is in bytes. */
        if (outRusagePeak) *outRusagePeak = (uint64_t)ru.ru_maxrss;
    }
}

static void k93_print_rss_checkpoint(const char *label) {
    uint64_t cur = 0, machPeak = 0, ruPeak = 0;
    k93_query_rss_bytes(&cur, &machPeak, &ruPeak);
    printf("[RSS] %s: current=%.2f MB mach_peak=%.2f MB rusage_peak=%.2f MB\n",
           label,
           (double)cur / (1024.0 * 1024.0),
           (double)machPeak / (1024.0 * 1024.0),
           (double)ruPeak / (1024.0 * 1024.0));
    fflush(stdout);
}

static void k93_remove_sqlite_files(NSFileManager *fm, NSString *dbPath) {
    [fm removeItemAtPath:dbPath error:nil];
    [fm removeItemAtPath:[dbPath stringByAppendingString:@"-wal"] error:nil];
    [fm removeItemAtPath:[dbPath stringByAppendingString:@"-shm"] error:nil];
}

static BOOL k93_verify_pdf_preheat_lru(K93PDFDocument *pdf, NSString **outDetail) {
    if (!pdf || pdf.pageCount < 3) {
        if (outDetail) *outDetail = @"skipped (<3 pages)";
        return YES;
    }
    CGSize vp = CGSizeMake(768.0, 960.0);
    [pdf clearCache];
    [pdf preheatNeighborsForPage:1 viewportSize:vp cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay];
    BOOL waited1 = [pdf waitForPreheatWithTimeout:10.0];
    NSUInteger cnt1 = pdf.preheatCacheCount;
    BOOL has0 = [pdf hasPreheatedPage:0];
    BOOL has2 = [pdf hasPreheatedPage:2];
    CGRect crop2 = CGRectZero;
    UIImage *img2 = [pdf preheatedUnderlayForPage:2
                                     viewportSize:vp
                                         cropMode:K93PDFCropModeAutoCrop
                                            theme:K93ThemeModeDay
                                      outCropRect:&crop2];
    BOOL hitOK = (img2 != nil && !CGRectIsEmpty(crop2));

    BOOL evictOK = YES;
    NSUInteger cnt2 = cnt1;
    if (pdf.pageCount >= 4) {
        [pdf preheatNeighborsForPage:2 viewportSize:vp cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay];
        BOOL waited2 = [pdf waitForPreheatWithTimeout:10.0];
        cnt2 = pdf.preheatCacheCount;
        evictOK = (waited2 && cnt2 <= 2 && ![pdf hasPreheatedPage:0] && [pdf hasPreheatedPage:3]);
    }

    NSUInteger bytes = pdf.preheatCacheBytes;
    [pdf clearCache];
    BOOL cleared = (pdf.preheatCacheCount == 0);

    BOOL ok = (waited1 && cnt1 <= 2 && has0 && has2 && hitOK && evictOK && cleared);
    if (outDetail) {
        *outDetail = [NSString stringWithFormat:@"cnt1=%lu(p0=%d,p2=%d,hit=%d) cnt2=%lu(evict=%d) bytes=%luKB clear=%d",
                      (unsigned long)cnt1, has0, has2, hitOK,
                      (unsigned long)cnt2, evictOK,
                      (unsigned long)(bytes / 1024), cleared];
    }
    return ok;
}

#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
static BOOL k93_verify_djvu_preheat_lru(K93DjVuDocument *djvu, NSString **outDetail) {
    if (!djvu || djvu.pageCount < 3) {
        if (outDetail) *outDetail = @"skipped (<3 pages)";
        return YES;
    }
    CGSize vp = CGSizeMake(768.0, 960.0);
    [djvu clearCache];
    [djvu preheatNeighborsForPage:1 viewportSize:vp cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay];
    BOOL waited1 = [djvu waitForPreheatWithTimeout:15.0];
    NSUInteger cnt1 = djvu.preheatCacheCount;
    BOOL has0 = [djvu hasPreheatedPage:0];
    BOOL has2 = [djvu hasPreheatedPage:2];
    CGRect crop2 = CGRectZero;
    UIImage *img2 = [djvu preheatedUnderlayForPage:2
                                      viewportSize:vp
                                          cropMode:K93PDFCropModeAutoCrop
                                             theme:K93ThemeModeDay
                                       outCropRect:&crop2];
    BOOL hitOK = (img2 != nil && !CGRectIsEmpty(crop2));

    BOOL evictOK = YES;
    NSUInteger cnt2 = cnt1;
    if (djvu.pageCount >= 4) {
        [djvu preheatNeighborsForPage:2 viewportSize:vp cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay];
        BOOL waited2 = [djvu waitForPreheatWithTimeout:15.0];
        cnt2 = djvu.preheatCacheCount;
        evictOK = (waited2 && cnt2 <= 2 && ![djvu hasPreheatedPage:0] && [djvu hasPreheatedPage:3]);
    }

    NSUInteger bytes = djvu.preheatCacheBytes;
    [djvu clearCache];
    BOOL cleared = (djvu.preheatCacheCount == 0);

    BOOL ok = (waited1 && cnt1 <= 2 && has0 && has2 && hitOK && evictOK && cleared);
    if (outDetail) {
        *outDetail = [NSString stringWithFormat:@"cnt1=%lu(p0=%d,p2=%d,hit=%d) cnt2=%lu(evict=%d) bytes=%luKB clear=%d",
                      (unsigned long)cnt1, has0, has2, hitOK,
                      (unsigned long)cnt2, evictOK,
                      (unsigned long)(bytes / 1024), cleared];
    }
    return ok;
}
#endif

static BOOL k93_benchmark_text_book_open(NSString *path,
                                         K93BookFormat fmt,
                                         K93Database *benchDB,
                                         double *outColdMs,
                                         double *outWarmMs,
                                         BOOL *outWarmCacheHit,
                                         NSInteger *outChapters,
                                         NSInteger *outPages,
                                         NSUInteger *outCh0Chars,
                                         CGSize *outRenderSize,
                                         NSString **outTitle,
                                         NSString **outErr) {
    if (outColdMs) *outColdMs = -1.0;
    if (outWarmMs) *outWarmMs = -1.0;
    if (outWarmCacheHit) *outWarmCacheHit = NO;
    if (outChapters) *outChapters = 0;
    if (outPages) *outPages = 0;
    if (outCh0Chars) *outCh0Chars = 0;
    if (outRenderSize) *outRenderSize = CGSizeZero;
    if (outTitle) *outTitle = @"";
    if (outErr) *outErr = nil;

    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    int64_t fileSize = [attrs[NSFileSize] longLongValue];
    NSDate *modDate = attrs[NSFileModificationDate];
    double fileMtime = modDate ? [modDate timeIntervalSince1970] : 0.0;

    K93Book *book = [[K93Book alloc] init];
    book.filePath = path;
    book.fileName = path.lastPathComponent;
    book.title = path.lastPathComponent.stringByDeletingPathExtension;
    book.format = fmt;
    book.fileSize = fileSize;
    book.fileMtime = fileMtime;
    K93Book *savedBook = [benchDB upsertBook:book];
    if (!savedBook || savedBook.bookId <= 0) {
        if (outErr) *outErr = @"failed to upsert book into benchmark DB";
        return NO;
    }
    [benchDB invalidateChapterCacheForBookId:savedBook.bookId];

    K93BookSettings *st = [K93BookSettings defaultSettingsForBookId:savedBook.bookId];
    st.fontSize = 18.0;
    st.themeMode = K93ThemeModeDay;
    K93TextLayoutConfig *cfg = [K93TextLayoutConfig configFromSettings:st
                                                          viewportSize:CGSizeMake(768.0, 960.0)];
    [[K93Theme themeForMode:K93ThemeModeDay] applyToTextLayoutConfig:cfg];

    BOOL coldOK = NO;
    double coldMs = 0.0;
    NSInteger chCount = 0;
    NSInteger pageCount = 0;
    NSUInteger ch0Chars = 0;
    CGSize renderSz = CGSizeZero;
    NSString *docTitle = @"";

    /* 1. Cold-open Page 1 (cache empty) */
    @autoreleasepool {
        NSError *err = nil;
        CFTimeInterval t0 = CACurrentMediaTime();
        K93CoreTextPaginator *pag = [K93CoreTextPaginator openBookSyncForTargetChapter:savedBook
                                                                              database:benchDB
                                                                                config:cfg
                                                                         targetChapter:0
                                                                    startBackgroundAll:NO
                                                                                 error:&err];
        UIImage *img = (pag && pag.totalPageCount > 0)
            ? [pag renderPageToImageAtIndex:0 scale:1.0 highlights:@[]]
            : nil;
        CFTimeInterval t1 = CACurrentMediaTime();
        coldMs = (t1 - t0) * 1000.0;

        if (err && outErr) *outErr = err.localizedDescription;
        if (pag && pag.document) {
            chCount = (NSInteger)pag.document.chapters.count;
            pageCount = pag.totalPageCount;
            docTitle = pag.document.title.length > 0 ? pag.document.title : savedBook.title;
            BOOL ch0HasBlocks = NO;
            BOOL ch0HasImage = NO;
            if (pag.document.chapters.count > 0) {
                K93TextChapter *ch0 = pag.document.chapters[0];
                ch0HasBlocks = (ch0.blocks.count > 0);
                for (K93TextBlock *blk in ch0.blocks) {
                    ch0Chars += blk.text.length;
                    if (blk.type == K93TextBlockImage) ch0HasImage = YES;
                }
            }
            if (img) renderSz = img.size;
            BOOL hasContent = (ch0Chars >= 20 || ch0HasImage || (ch0HasBlocks && pageCount >= 1));
            coldOK = (chCount >= 1 && pageCount >= 1 && hasContent &&
                      img != nil && img.size.width > 100.0 && img.size.height > 100.0);

            /* Ensure chapter_cache is populated for the warm-open pass if startBackgroundAll:NO didn't write it */
            K93ChapterCacheEntry *existing = [benchDB chapterCacheForBookId:savedBook.bookId
                                                                  fileMtime:savedBook.fileMtime
                                                                   fileSize:savedBook.fileSize
                                                                    fontKey:[cfg fontCacheKey]
                                                                viewportKey:[cfg viewportCacheKey]];
            if (!existing && chCount > 0) {
                NSMutableArray<NSNumber *> *counts = [NSMutableArray arrayWithCapacity:(NSUInteger)chCount];
                NSInteger sum = 0;
                for (NSInteger ci = 0; ci < chCount; ci++) {
                    NSInteger c = MAX(1, [pag pageCountForChapter:ci]);
                    [counts addObject:@(c)];
                    sum += c;
                }
                K93ChapterCacheEntry *ce = [[K93ChapterCacheEntry alloc] init];
                ce.bookId = savedBook.bookId;
                ce.fileMtime = savedBook.fileMtime;
                ce.fileSize = savedBook.fileSize;
                ce.fontKey = [cfg fontCacheKey];
                ce.viewportKey = [cfg viewportCacheKey];
                ce.chapterPageCounts = counts;
                ce.totalPages = MAX(pageCount, sum);
                ce.tocJSON = [K93TextDocument serializeTOCToJSON:pag.document.tableOfContents ?: @[]] ?: @"[]";
                [benchDB upsertChapterCache:ce];
            }
        }
        [pag clearCaches];
    }

    /* 2. Warm-open Page 1 (SQLite v2 chapter_cache hit) */
    BOOL warmOK = NO;
    BOOL warmCacheHit = NO;
    double warmMs = 0.0;
    @autoreleasepool {
        NSError *err2 = nil;
        CFTimeInterval t2 = CACurrentMediaTime();
        K93CoreTextPaginator *pag2 = [K93CoreTextPaginator openBookSyncForTargetChapter:savedBook
                                                                               database:benchDB
                                                                                 config:cfg
                                                                          targetChapter:0
                                                                     startBackgroundAll:NO
                                                                                  error:&err2];
        UIImage *img2 = (pag2 && pag2.totalPageCount > 0)
            ? [pag2 renderPageToImageAtIndex:0 scale:1.0 highlights:@[]]
            : nil;
        CFTimeInterval t3 = CACurrentMediaTime();
        warmMs = (t3 - t2) * 1000.0;

        if (pag2) {
            warmCacheHit = pag2.usedChapterCache;
            warmOK = (pag2.totalPageCount >= 1 && img2 != nil &&
                      img2.size.width > 100.0 && img2.size.height > 100.0 && warmCacheHit);
        } else if (err2 && outErr && !*outErr) {
            *outErr = err2.localizedDescription;
        }
        [pag2 clearCaches];
    }

    if (outColdMs) *outColdMs = coldMs;
    if (outWarmMs) *outWarmMs = warmMs;
    if (outWarmCacheHit) *outWarmCacheHit = warmCacheHit;
    if (outChapters) *outChapters = chCount;
    if (outPages) *outPages = pageCount;
    if (outCh0Chars) *outCh0Chars = ch0Chars;
    if (outRenderSize) *outRenderSize = renderSz;
    if (outTitle) *outTitle = docTitle;
    return (coldOK && warmOK);
}

@implementation K93SelfTest

+ (int)runSelfTestWithBooksDir:(nullable NSString *)booksDir
                      wifiPort:(uint16_t)wifiPort {
    return [self runSelfTestWithBooksDir:booksDir realBooksDir:nil wifiPort:wifiPort];
}

+ (int)runSelfTestWithBooksDir:(nullable NSString *)booksDir
                  realBooksDir:(nullable NSString *)realBooksDir
                      wifiPort:(uint16_t)wifiPort {
    NSString *rootDir = booksDir.length > 0 ? booksDir : K93DefaultLibraryDirectory;
    NSFileManager *fm = [NSFileManager defaultManager];

    __block int passed = 0;
    __block int failed = 0;

    void (^record)(BOOL, NSString *, NSString *) = ^(BOOL ok, NSString *name, NSString *detail) {
        if (ok) {
            passed++;
            printf("[PASS] %s: %s\n", name.UTF8String, detail.UTF8String);
        } else {
            failed++;
            printf("[FAIL] %s: %s\n", name.UTF8String, detail.UTF8String);
        }
        fflush(stdout);
    };

    printf("=== K93Reader v0.4.0 On-Device Silicon Self-Test ===\n");
    printf("Books directory: %s\n", rootDir.UTF8String);
    if (realBooksDir.length > 0) {
        printf("Real books directory: %s\n", realBooksDir.UTF8String);
    }
    printf("OS: %s\n", [[NSProcessInfo processInfo] operatingSystemVersionString].UTF8String);
    fflush(stdout);

    NSString *epubPath = [rootDir stringByAppendingPathComponent:@"sample-guide.epub"];
    NSString *mdPath   = [rootDir stringByAppendingPathComponent:@"sample-notes.md"];
    NSString *pdfPath  = [rootDir stringByAppendingPathComponent:@"sample-margins.pdf"];
    NSString *cbzPath  = [rootDir stringByAppendingPathComponent:@"sample-comic.cbz"];

    /* 1. EPUB Parsing + 2. CoreText Pagination & Reflow */
    @autoreleasepool {
        if (![fm fileExistsAtPath:epubPath]) {
            record(NO, @"EPUB Parse", [NSString stringWithFormat:@"Missing %@", epubPath]);
            record(NO, @"CoreText Pagination", @"Skipped (missing EPUB)");
        } else {
            NSError *err = nil;
            K93TextDocument *doc = [K93EPUBParser parseEPUBAtPath:epubPath error:&err];
            NSMutableString *allText = [NSMutableString string];
            for (K93TextChapter *ch in doc.chapters) {
                [allText appendString:[ch plainText] ?: @""];
                [allText appendString:@"\n"];
            }
            BOOL hasPolish = ([allText rangeOfString:@"zażółć gęślą jaźń"].location != NSNotFound);
            BOOL epubOK = (doc != nil && doc.title.length > 0 && doc.chapters.count >= 2 &&
                           doc.tableOfContents.count >= 2 && doc.coverImageData.length > 0 && hasPolish);
            record(epubOK, @"EPUB Parse",
                   [NSString stringWithFormat:@"title='%@' chapters=%lu toc=%lu cover=%luB polish=%@",
                    doc.title ?: @"", (unsigned long)doc.chapters.count,
                    (unsigned long)doc.tableOfContents.count, (unsigned long)doc.coverImageData.length,
                    hasPolish ? @"YES" : @"NO"]);

            if (doc) {
                K93CoreTextPaginator *pag = [[K93CoreTextPaginator alloc] initWithDocument:doc];
                K93BookSettings *s16 = [K93BookSettings defaultSettingsForBookId:1];
                s16.fontSize = 16.0;
                s16.themeMode = K93ThemeModeDay;
                K93TextLayoutConfig *cfg16 = [K93TextLayoutConfig configFromSettings:s16 viewportSize:CGSizeMake(768.0, 960.0)];
                [[K93Theme themeForMode:K93ThemeModeDay] applyToTextLayoutConfig:cfg16];
                [pag paginateWithConfig:cfg16];
                NSInteger pages16 = pag.totalPageCount;
                NSInteger midOffset = [pag globalCharOffsetForPageIndex:MIN(1, MAX(0, pages16 - 1))];

                UIImage *rendered = [pag renderPageToImageAtIndex:0 scale:1.0 highlights:@[]];
                NSArray<K93SearchResult *> *hits = [pag searchText:@"zażółć" maxResults:10];

                K93BookSettings *s28 = [K93BookSettings defaultSettingsForBookId:1];
                s28.fontSize = 28.0;
                s28.themeMode = K93ThemeModeNight;
                K93TextLayoutConfig *cfg28 = [K93TextLayoutConfig configFromSettings:s28 viewportSize:CGSizeMake(768.0, 960.0)];
                [[K93Theme themeForMode:K93ThemeModeNight] applyToTextLayoutConfig:cfg28];
                [pag paginateWithConfig:cfg28];
                NSInteger pages28 = pag.totalPageCount;
                NSInteger restoredPage = [pag globalPageIndexForGlobalCharOffset:midOffset];

                BOOL ctOK = (pages16 >= 1 && pages28 > pages16 && rendered != nil &&
                             rendered.size.width > 100.0 && hits.count >= 1 &&
                             restoredPage >= 0 && restoredPage < pages28);
                record(ctOK, @"CoreText Pagination & Reflow",
                       [NSString stringWithFormat:@"16pt=%ldp -> 28pt=%ldp restoredPage=%ld render=%.0fx%.0f searchHits=%lu",
                        (long)pages16, (long)pages28, (long)restoredPage,
                        rendered.size.width, rendered.size.height, (unsigned long)hits.count]);
                [pag clearCaches];
            } else {
                record(NO, @"CoreText Pagination & Reflow", @"EPUB parse failed");
            }
        }
    }
    k93_print_rss_checkpoint("After sample EPUB");

    /* 3. Markdown Parsing + CoreText Pagination */
    @autoreleasepool {
        if (![fm fileExistsAtPath:mdPath]) {
            record(NO, @"Markdown Parse & Paginate", [NSString stringWithFormat:@"Missing %@", mdPath]);
        } else {
            NSError *err = nil;
            K93TextDocument *mdDoc = [K93MarkupParser parseMarkdownAtPath:mdPath error:&err];
            NSMutableString *plain = [NSMutableString string];
            for (K93TextChapter *ch in mdDoc.chapters) {
                [plain appendString:[ch plainText] ?: @""];
                [plain appendString:@"\n"];
            }
            BOOL hasPolish = ([plain rangeOfString:@"zażółć gęślą jaźń"].location != NSNotFound);

            K93CoreTextPaginator *pag = mdDoc ? [[K93CoreTextPaginator alloc] initWithDocument:mdDoc] : nil;
            if (pag) {
                K93BookSettings *st = [K93BookSettings defaultSettingsForBookId:2];
                K93TextLayoutConfig *cfg = [K93TextLayoutConfig configFromSettings:st viewportSize:CGSizeMake(768.0, 960.0)];
                [pag paginateWithConfig:cfg];
            }
            BOOL mdOK = (mdDoc != nil && mdDoc.chapters.count >= 1 && hasPolish && pag.totalPageCount >= 1);
            record(mdOK, @"Markdown Parse & Paginate",
                   [NSString stringWithFormat:@"chapters=%lu pages=%ld polish=%@",
                    (unsigned long)mdDoc.chapters.count, (long)pag.totalPageCount,
                    hasPolish ? @"YES" : @"NO"]);
            [pag clearCaches];
        }
    }

    /* 4. PDF Loading + Smart Auto-Margin-Crop + Night LUT + 4x CATiledLayer + (page+/-1) Pre-Heat LRU */
    @autoreleasepool {
        if (![fm fileExistsAtPath:pdfPath]) {
            record(NO, @"PDF Auto-Crop & Render", [NSString stringWithFormat:@"Missing %@", pdfPath]);
        } else {
            K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:pdfPath];
            CGRect mediaBox = [pdf mediaBoxForPage:0];
            CGRect cropBox = [pdf autoCropBoxForPage:0 mode:K93PDFCropModeAutoCrop];
            CGRect oddEvenBox = [pdf autoCropBoxForPage:0 mode:K93PDFCropModeAutoCropOddEven];

            CGFloat mediaArea = mediaBox.size.width * mediaBox.size.height;
            CGFloat cropArea = cropBox.size.width * cropBox.size.height;
            BOOL tightened = (mediaArea > 1.0 && cropArea > 1.0 && cropArea < mediaArea * 0.85);

            UIImage *dayImg = [pdf renderPage:0 targetSize:CGSizeMake(500.0, 650.0) scale:1.0
                                     cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay];
            UIImage *nightImg = [pdf renderPage:0 targetSize:CGSizeMake(500.0, 650.0) scale:1.0
                                       cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeNight];
            double dayLuma = 0.0, nightLuma = 1.0;
            BOOL lumaOK = (k93_sample_image_corner_luma(dayImg, &dayLuma) &&
                           k93_sample_image_corner_luma(nightImg, &nightLuma) &&
                           dayLuma > 0.7 && nightLuma < 0.35);

            BOOL pdfOK = (pdf != nil && pdf.pageCount >= 4 && pdf.tableOfContents.count >= 1 &&
                          tightened && !CGRectIsEmpty(oddEvenBox) && dayImg != nil && nightImg != nil && lumaOK);
            record(pdfOK, @"PDF Auto-Crop & Night LUT",
                   [NSString stringWithFormat:@"pages=%ld toc=%lu media=%.0fx%.0f crop=%.0fx%.0f (%.1f%% area) dayLuma=%.2f nightLuma=%.2f",
                    (long)pdf.pageCount, (unsigned long)pdf.tableOfContents.count,
                    mediaBox.size.width, mediaBox.size.height,
                    cropBox.size.width, cropBox.size.height,
                    (mediaArea > 0 ? (cropArea * 100.0 / mediaArea) : 0.0),
                    dayLuma, nightLuma]);

            NSString *preheatDetail = nil;
            BOOL preheatOK = k93_verify_pdf_preheat_lru(pdf, &preheatDetail);
            record(preheatOK, @"PDF (page+/-1) Pre-Heat & 2-Page LRU", preheatDetail ?: @"done");
            [pdf clearCache];

            NSMutableString *tileLog = [NSMutableString string];
            BOOL tileOK = [K93TiledPDFView runSharpZoomSelfTestForPDFAtPath:pdfPath log:tileLog];
            NSString *cleanLog = [[tileLog stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                  stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
            record(tileOK, @"PDF 4x CATiledLayer Sharp Zoom (sample)", cleanLog.length > 0 ? cleanLog : @"done");
        }
    }
    k93_print_rss_checkpoint("After sample PDF + CATiledLayer + Pre-Heat");

    /* 5. CBZ Loading + Natural Numeric Sort + Downsampled Decode */
    @autoreleasepool {
        if (![fm fileExistsAtPath:cbzPath]) {
            record(NO, @"CBZ Natural Sort & Decode", [NSString stringWithFormat:@"Missing %@", cbzPath]);
        } else {
            K93CBZDocument *cbz = [[K93CBZDocument alloc] initWithFilePath:cbzPath];
            NSInteger idx2 = -1, idx10 = -1;
            for (NSUInteger i = 0; i < cbz.entryNames.count; i++) {
                NSString *base = cbz.entryNames[i].lastPathComponent.lowercaseString;
                if ([base isEqualToString:@"page2.png"]) idx2 = (NSInteger)i;
                if ([base isEqualToString:@"page10.png"]) idx10 = (NSInteger)i;
            }
            BOOL sortOK = (idx2 >= 0 && idx10 >= 0 && idx2 < idx10);
            UIImage *img = [cbz imageForPage:0 targetPixelSize:CGSizeMake(400.0, 600.0) autoCrop:YES];
            CGFloat pxW = img ? (img.size.width * img.scale) : 0.0;
            CGFloat pxH = img ? (img.size.height * img.scale) : 0.0;
            BOOL decodeOK = (img != nil && pxW > 10.0 && pxH > 10.0 && pxW <= 610.0 && pxH <= 610.0);

            record(sortOK && decodeOK && cbz.pageCount >= 12, @"CBZ Natural Sort & Decode",
                   [NSString stringWithFormat:@"pages=%ld page2_idx=%ld page10_idx=%ld decoded=%.0fx%.0fpx",
                    (long)cbz.pageCount, (long)idx2, (long)idx10, pxW, pxH]);
            [cbz clearCache];
        }
    }

    /* 6. SQLite3 K93Database CRUD & Persistence */
    @autoreleasepool {
        NSString *tmpDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                               [NSString stringWithFormat:@"k93_selftest_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, tmpDBPath);

        NSError *dbErr = nil;
        K93Database *db = [[K93Database alloc] initWithPath:tmpDBPath error:&dbErr];
        BOOL dbOK = NO;
        NSString *detail = @"init failed";

        if (db) {
            K93Book *b = [[K93Book alloc] init];
            b.filePath = @"/tmp/selftest-book.epub";
            b.fileName = @"selftest-book.epub";
            b.title = @"Self Test Book";
            b.author = @"K93 Author";
            b.format = K93BookFormatEPUB;
            b.fileSize = 12345;
            K93Book *saved = [db upsertBook:b];

            BOOL progOK = [db updateProgressForBookId:saved.bookId currentPage:7 totalPages:42
                                       currentChapter:2 charOffset:3456 progress:0.19];

            K93Bookmark *bm = [[K93Bookmark alloc] init];
            bm.bookId = saved.bookId;
            bm.pageIndex = 7;
            bm.chapterIndex = 2;
            bm.charOffset = 3456;
            bm.label = @"Chapter 3";
            bm.excerpt = @"Polish: zażółć";
            K93Bookmark *savedBM = [db addBookmark:bm];

            K93Highlight *hl = [[K93Highlight alloc] init];
            hl.bookId = saved.bookId;
            hl.chapterIndex = 2;
            hl.charOffset = 100;
            hl.charLength = 24;
            hl.pageIndex = 7;
            hl.selectedText = @"zażółć gęślą jaźń";
            hl.note = @"initial";
            hl.colorHex = @"#FFE58F";
            K93Highlight *savedHL = [db addHighlight:hl];
            BOOL noteOK = [db updateHighlightNote:@"updated note" forHighlightId:savedHL.highlightId];

            K93BookSettings *st = [K93BookSettings defaultSettingsForBookId:saved.bookId];
            st.themeMode = K93ThemeModeSepia;
            st.fontSize = 22.0;
            st.pdfCropMode = K93PDFCropModeAutoCropOddEven;
            BOOL stOK = [db saveSettings:st];
            [db close];

            /* Reopen from disk to prove genuine SQLite persistence */
            K93Database *db2 = [[K93Database alloc] initWithPath:tmpDBPath error:&dbErr];
            K93Book *reloaded = [db2 bookForId:saved.bookId];
            NSArray<K93Bookmark *> *bms = [db2 bookmarksForBookId:saved.bookId];
            NSArray<K93Highlight *> *hls = [db2 highlightsForBookId:saved.bookId];
            K93BookSettings *reSt = [db2 settingsForBookId:saved.bookId];

            dbOK = (progOK && noteOK && stOK && savedBM.bookmarkId > 0 && savedHL.highlightId > 0 &&
                    reloaded != nil && reloaded.currentPage == 7 && reloaded.charOffset == 3456 &&
                    bms.count == 1 && hls.count == 1 && [hls[0].note isEqualToString:@"updated note"] &&
                    reSt.themeMode == K93ThemeModeSepia && fabs(reSt.fontSize - 22.0) < 0.01);
            detail = [NSString stringWithFormat:@"schema=v%ld bookId=%lld page=%ld bms=%lu hls=%lu theme=%ld",
                      (long)db2.schemaVersion, reloaded.bookId, (long)reloaded.currentPage,
                      (unsigned long)bms.count, (unsigned long)hls.count, (long)reSt.themeMode];
            [db2 close];
        }
        k93_remove_sqlite_files(fm, tmpDBPath);
        record(dbOK, @"SQLite3 Database CRUD", detail);
    }

    /* 6b. SQLite Schema v1 -> v2 Migration & chapter_cache Hit/Miss Verification */
    @autoreleasepool {
        NSString *migDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                               [NSString stringWithFormat:@"k93_mig_v1v2_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, migDBPath);

        BOOL v1Seeded = NO;
        sqlite3 *rawDB = NULL;
        if (sqlite3_open(migDBPath.UTF8String, &rawDB) == SQLITE_OK && rawDB != NULL) {
            const char *v1DDL =
                "CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);"
                "CREATE TABLE books ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  path TEXT NOT NULL UNIQUE, filename TEXT NOT NULL, title TEXT NOT NULL,"
                "  author TEXT NOT NULL DEFAULT '', language TEXT NOT NULL DEFAULT '',"
                "  format INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0,"
                "  file_mtime REAL NOT NULL DEFAULT 0, partial_md5 TEXT NOT NULL DEFAULT '',"
                "  cover_path TEXT NOT NULL DEFAULT '', total_pages INTEGER NOT NULL DEFAULT 0,"
                "  current_page INTEGER NOT NULL DEFAULT 0, current_chapter INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, progress REAL NOT NULL DEFAULT 0.0,"
                "  last_opened REAL NOT NULL DEFAULT 0, added_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE bookmarks ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  page_index INTEGER NOT NULL DEFAULT 0, chapter_index INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, label TEXT NOT NULL DEFAULT '',"
                "  excerpt TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE highlights ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  chapter_index INTEGER NOT NULL DEFAULT 0, char_offset INTEGER NOT NULL DEFAULT 0,"
                "  char_length INTEGER NOT NULL DEFAULT 0, page_index INTEGER NOT NULL DEFAULT 0,"
                "  selected_text TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',"
                "  color_hex TEXT NOT NULL DEFAULT '#FFE58F', created_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE book_settings ("
                "  book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,"
                "  theme_mode INTEGER NOT NULL DEFAULT 0, font_family TEXT NOT NULL DEFAULT 'Georgia',"
                "  font_size REAL NOT NULL DEFAULT 19.0, line_height REAL NOT NULL DEFAULT 1.45,"
                "  margin_h REAL NOT NULL DEFAULT 44.0, margin_v REAL NOT NULL DEFAULT 36.0,"
                "  text_alignment INTEGER NOT NULL DEFAULT 1, pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
                "  reading_direction INTEGER NOT NULL DEFAULT 0, two_page_spread INTEGER NOT NULL DEFAULT 0,"
                "  show_footer INTEGER NOT NULL DEFAULT 1, updated_at REAL NOT NULL DEFAULT 0"
                ");"
                "INSERT INTO schema_meta(key, value) VALUES('schema_version', '1');"
                "INSERT INTO books(id, path, filename, title, author, format, file_size, file_mtime, total_pages, current_page, progress) "
                "  VALUES(1, '/tmp/v1-legacy.epub', 'v1-legacy.epub', 'Legacy Book', 'V1 Author', 1, 98765, 1700000123.0, 120, 33, 0.275);"
                "INSERT INTO bookmarks(book_id, page_index, label, excerpt) VALUES(1, 33, 'Saved Spot', 'v1 preserved');"
                "INSERT INTO highlights(book_id, page_index, selected_text, note) VALUES(1, 33, 'important quote', 'v1 note');"
                "INSERT INTO book_settings(book_id, theme_mode, font_size) VALUES(1, 3, 21.0);"
                "PRAGMA user_version = 1;";
            v1Seeded = (sqlite3_exec(rawDB, v1DDL, NULL, NULL, NULL) == SQLITE_OK);
            sqlite3_close(rawDB);
        }

        NSError *migErr = nil;
        K93Database *migDB = v1Seeded ? [[K93Database alloc] initWithPath:migDBPath error:&migErr] : nil;
        BOOL migOK = NO;
        NSString *migDetail = migErr.localizedDescription ?: @"v1 seed failed";

        if (migDB) {
            K93Book *v1Book = [migDB bookForId:1];
            NSArray<K93Bookmark *> *v1BMs = [migDB bookmarksForBookId:1];
            NSArray<K93Highlight *> *v1HLs = [migDB highlightsForBookId:1];
            K93BookSettings *v1St = [migDB settingsForBookId:1];
            BOOL v1Preserved = (migDB.schemaVersion == K93_DB_SCHEMA_VERSION &&
                                v1Book != nil && [v1Book.title isEqualToString:@"Legacy Book"] &&
                                v1Book.currentPage == 33 && v1BMs.count == 1 && v1HLs.count == 1 &&
                                v1St.themeMode == K93ThemeModeNight && fabs(v1St.fontSize - 21.0) < 0.01);

            BOOL renameOK = [migDB updateTitle:@"Renamed Legacy Book" forBookId:1] &&
                            [[migDB bookForId:1].title isEqualToString:@"Renamed Legacy Book"];
            BOOL resetOK = [migDB resetProgressForBookId:1] &&
                           ([migDB bookForId:1].currentPage == 0 && [migDB bookForId:1].progress < 0.001);

            /* chapter_cache miss -> upsert -> hit -> stale miss -> invalidate -> clear */
            K93ChapterCacheEntry *miss1 = [migDB chapterCacheForBookId:1
                                                             fileMtime:1700000123.0
                                                              fileSize:98765
                                                               fontKey:@"Georgia:18.0:1.45:44:36:1"
                                                           viewportKey:@"768x960"];
            K93ChapterCacheEntry *ce = [[K93ChapterCacheEntry alloc] init];
            ce.bookId = 1;
            ce.fileMtime = 1700000123.0;
            ce.fileSize = 98765;
            ce.fontKey = @"Georgia:18.0:1.45:44:36:1";
            ce.viewportKey = @"768x960";
            ce.chapterPageCounts = @[@4, @11, @9];
            ce.totalPages = 24;
            ce.tocJSON = @"[{\"title\":\"Ch 1\",\"chapterIndex\":0,\"pageIndex\":-1,\"level\":0}]";
            BOOL upsertOK = [migDB upsertChapterCache:ce];
            NSInteger countAfterUpsert = [migDB chapterCacheCount];

            K93ChapterCacheEntry *hit = [migDB chapterCacheForBookId:1
                                                           fileMtime:1700000123.0
                                                            fileSize:98765
                                                             fontKey:@"Georgia:18.0:1.45:44:36:1"
                                                         viewportKey:@"768x960"];
            K93ChapterCacheEntry *staleMtimeMiss = [migDB chapterCacheForBookId:1
                                                                      fileMtime:1700009999.0
                                                                       fileSize:98765
                                                                        fontKey:@"Georgia:18.0:1.45:44:36:1"
                                                                    viewportKey:@"768x960"];
            K93ChapterCacheEntry *staleFontMiss = [migDB chapterCacheForBookId:1
                                                                     fileMtime:1700000123.0
                                                                      fileSize:98765
                                                                       fontKey:@"Avenir:22.0:1.45:44:36:1"
                                                                   viewportKey:@"768x960"];
            BOOL hitOK = (hit != nil && hit.totalPages == 24 && hit.chapterPageCounts.count == 3 &&
                          [hit.chapterPageCounts[1] integerValue] == 11 && hit.tocJSON.length > 10);
            BOOL invOK = [migDB invalidateChapterCacheForBookId:1] && ([migDB chapterCacheCount] == 0);
            BOOL clearOK = [migDB upsertChapterCache:ce] && [migDB clearChapterCache] && ([migDB chapterCacheCount] == 0);

            migOK = (v1Preserved && renameOK && resetOK && miss1 == nil && upsertOK &&
                     countAfterUpsert == 1 && hitOK && staleMtimeMiss == nil &&
                     staleFontMiss == nil && invOK && clearOK);
            migDetail = [NSString stringWithFormat:@"v1->v%ld preserved=%d rename=%d reset=%d miss=%d hit=%d(24p) staleMiss=%d inv=%d clear=%d",
                         (long)migDB.schemaVersion, v1Preserved, renameOK, resetOK,
                         (miss1 == nil), hitOK, (staleMtimeMiss == nil && staleFontMiss == nil), invOK, clearOK];
            [migDB close];
        }
        k93_remove_sqlite_files(fm, migDBPath);
        record(migOK, @"SQLite Schema v1->v3 & chapter_cache", migDetail);
    }

    /* 6c. SQLite Schema v2 -> v3 Migration (dictionary_cache + audiobook duration/position) */
    @autoreleasepool {
        NSString *migV2Path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                               [NSString stringWithFormat:@"k93_mig_v2v3_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, migV2Path);

        BOOL v2Seeded = NO;
        sqlite3 *rawV2 = NULL;
        if (sqlite3_open(migV2Path.UTF8String, &rawV2) == SQLITE_OK && rawV2 != NULL) {
            const char *v2DDL =
                "CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);"
                "CREATE TABLE books ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  path TEXT NOT NULL UNIQUE, filename TEXT NOT NULL, title TEXT NOT NULL,"
                "  author TEXT NOT NULL DEFAULT '', language TEXT NOT NULL DEFAULT '',"
                "  format INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0,"
                "  file_mtime REAL NOT NULL DEFAULT 0, partial_md5 TEXT NOT NULL DEFAULT '',"
                "  cover_path TEXT NOT NULL DEFAULT '', total_pages INTEGER NOT NULL DEFAULT 0,"
                "  current_page INTEGER NOT NULL DEFAULT 0, current_chapter INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, progress REAL NOT NULL DEFAULT 0.0,"
                "  last_opened REAL NOT NULL DEFAULT 0, added_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE bookmarks ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  page_index INTEGER NOT NULL DEFAULT 0, chapter_index INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, label TEXT NOT NULL DEFAULT '',"
                "  excerpt TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE highlights ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  chapter_index INTEGER NOT NULL DEFAULT 0, char_offset INTEGER NOT NULL DEFAULT 0,"
                "  char_length INTEGER NOT NULL DEFAULT 0, page_index INTEGER NOT NULL DEFAULT 0,"
                "  selected_text TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',"
                "  color_hex TEXT NOT NULL DEFAULT '#FFE58F', created_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE book_settings ("
                "  book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,"
                "  theme_mode INTEGER NOT NULL DEFAULT 0, font_family TEXT NOT NULL DEFAULT 'Georgia',"
                "  font_size REAL NOT NULL DEFAULT 19.0, line_height REAL NOT NULL DEFAULT 1.45,"
                "  margin_h REAL NOT NULL DEFAULT 44.0, margin_v REAL NOT NULL DEFAULT 36.0,"
                "  text_alignment INTEGER NOT NULL DEFAULT 1, pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
                "  reading_direction INTEGER NOT NULL DEFAULT 0, two_page_spread INTEGER NOT NULL DEFAULT 0,"
                "  show_footer INTEGER NOT NULL DEFAULT 1, updated_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE chapter_cache ("
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  file_mtime REAL NOT NULL, file_size INTEGER NOT NULL,"
                "  font_key TEXT NOT NULL, viewport_key TEXT NOT NULL,"
                "  chapter_page_counts_json TEXT NOT NULL DEFAULT '[]',"
                "  total_pages INTEGER NOT NULL DEFAULT 0, toc_json TEXT NOT NULL DEFAULT '[]',"
                "  updated_at REAL NOT NULL DEFAULT 0,"
                "  PRIMARY KEY (book_id, file_mtime, file_size, font_key, viewport_key)"
                ");"
                "INSERT INTO schema_meta(key, value) VALUES('schema_version', '2');"
                "INSERT INTO books(id, path, filename, title, author, format, file_size, file_mtime, total_pages, current_page, progress) "
                "  VALUES(1, '/tmp/v2-classic.fb2', 'v2-classic.fb2', 'V2 Book', 'V2 Author', 7, 55555, 1732000000.0, 200, 44, 0.22);"
                "INSERT INTO chapter_cache(book_id, file_mtime, file_size, font_key, viewport_key, chapter_page_counts_json, total_pages, toc_json, updated_at) "
                "  VALUES(1, 1732000000.0, 55555, 'Georgia:19.0', '768x960', '[10,20]', 30, '[]', 1732000100.0);"
                "PRAGMA user_version = 2;";
            v2Seeded = (sqlite3_exec(rawV2, v2DDL, NULL, NULL, NULL) == SQLITE_OK);
            sqlite3_close(rawV2);
        }

        NSError *v2Err = nil;
        K93Database *v2DB = v2Seeded ? [[K93Database alloc] initWithPath:migV2Path error:&v2Err] : nil;
        BOOL v2MigOK = NO;
        NSString *v2Detail = v2Err.localizedDescription ?: @"v2 seed failed";

        if (v2DB) {
            K93Book *v2Book = [v2DB bookForId:1];
            K93ChapterCacheEntry *v2Cache = [v2DB chapterCacheForBookId:1
                                                              fileMtime:1732000000.0
                                                               fileSize:55555
                                                                fontKey:@"Georgia:19.0"
                                                            viewportKey:@"768x960"];
            BOOL preserved = (v2DB.schemaVersion == 3 &&
                              v2Book != nil && [v2Book.title isEqualToString:@"V2 Book"] &&
                              v2Book.currentPage == 44 && v2Cache != nil && v2Cache.totalPages == 30);

            BOOL audioWriteOK = [v2DB updateAudiobookPosition:1234.5
                                                     duration:21600.0
                                               currentChapter:3
                                                     progress:0.057
                                                    forBookId:1];
            double readPos = 0.0, readDur = 0.0;
            BOOL audioReadOK = [v2DB readAudiobookPosition:&readPos duration:&readDur forBookId:1] &&
                               fabs(readPos - 1234.5) < 0.01 && fabs(readDur - 21600.0) < 0.01;

            K93DictionaryCacheRecord *rec = [[K93DictionaryCacheRecord alloc] init];
            rec.word = @"selftest";
            rec.lang = @"en";
            rec.phonetic = @"/self-test/";
            rec.definitionsJSON = @"[{\"partOfSpeech\":\"noun\",\"definitions\":[\"automated check\"]}]";
            rec.source = @"dictionaryapi.dev";
            rec.updatedAt = 1734200000.0;
            BOOL dictUpsertOK = [v2DB upsertDictionaryCache:rec];
            K93DictionaryCacheRecord *dictHit = [v2DB dictionaryCacheForWord:@"selftest" lang:@"en"];
            BOOL dictReadOK = (dictHit != nil && [dictHit.phonetic isEqualToString:@"/self-test/"] &&
                               [v2DB dictionaryCacheCount] == 1);
            BOOL dictDelOK = [v2DB deleteDictionaryCacheForWord:@"selftest" lang:@"en"] &&
                             ([v2DB dictionaryCacheCount] == 0);

            v2MigOK = (preserved && audioWriteOK && audioReadOK && dictUpsertOK && dictReadOK && dictDelOK);
            v2Detail = [NSString stringWithFormat:@"v2->v%ld preserved=%d audioCols=%d/%d dictCRUD=%d/%d/%d",
                        (long)v2DB.schemaVersion, preserved, audioWriteOK, audioReadOK,
                        dictUpsertOK, dictReadOK, dictDelOK];
            [v2DB close];
        }
        k93_remove_sqlite_files(fm, migV2Path);
        record(v2MigOK, @"SQLite Schema v2->v3 Migration", v2Detail);
    }

    /* 7. Live Wi-Fi HTTP Server (GET / + 80 KB POST /upload + stats + GET /books + GET /books/<name> + DELETE) */
    @autoreleasepool {
        NSString *tmpWifiDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"k93_wifi_st_%d", getpid()]];
        [fm removeItemAtPath:tmpWifiDir error:nil];
        [fm createDirectoryAtPath:tmpWifiDir withIntermediateDirectories:YES attributes:nil error:nil];

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevCCEnabled = [reg isModuleEnabled:K93ModuleIdControlCenter];
        K93ServerMode prevMode = [K93WiFiServer savedServerMode];
        BOOL prevPinEnabled = [K93WiFiServer savedPinEnabled];
        NSString *prevPinCode = [K93WiFiServer savedPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:YES];

        K93WiFiServer *srv = [[K93WiFiServer alloc] initWithRootDirectory:tmpWifiDir];
        srv.pinEnabled = NO;
        NSError *srvErr = nil;
        BOOL started = [srv startWithMode:K93ServerModeFullControl
                                     port:wifiPort
                             loopbackOnly:YES
                                    error:&srvErr];
        BOOL wifiOK = NO;
        NSString *wifiDetail = srvErr.localizedDescription ?: @"start failed";

        if (started && srv.boundPort > 0) {
            usleep(50000);
            uint16_t port = srv.boundPort;

            /* GET / */
            NSData *getReq = [@"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            NSData *getResp = k93_loopback_http_exchange(port, getReq);
            NSString *getStr = getResp ? [[NSString alloc] initWithData:getResp encoding:NSUTF8StringEncoding] : @"";
            BOOL getOK = ([getStr rangeOfString:@"200 OK"].location != NSNotFound &&
                          [getStr rangeOfString:@"K93Reader Control Center"].location != NSNotFound &&
                          [getStr rangeOfString:@"DjVu"].location != NSNotFound &&
                          [getStr rangeOfString:@".fb2.zip"].location != NSNotFound);

            /* POST /upload with 80 KB payload (> 64 KB chunk boundary!) */
            NSMutableData *payload = [NSMutableData dataWithCapacity:81920];
            uint8_t pattern[256];
            for (int i = 0; i < 256; i++) pattern[i] = (uint8_t)i;
            for (int r = 0; r < 320; r++) [payload appendBytes:pattern length:256]; /* 81920 bytes */

            NSString *boundary = @"----K93SelfTestBoundary98765";
            NSMutableData *mpBody = [NSMutableData data];
            [mpBody appendData:[[NSString stringWithFormat:
                                 @"--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"stream-test.fb2.zip\"\r\n"
                                 @"Content-Type: application/octet-stream\r\n\r\n", boundary]
                                dataUsingEncoding:NSUTF8StringEncoding]];
            [mpBody appendData:payload];
            [mpBody appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary]
                                dataUsingEncoding:NSUTF8StringEncoding]];

            NSMutableData *postReq = [NSMutableData data];
            [postReq appendData:[[NSString stringWithFormat:
                                  @"POST /upload HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                                  @"Content-Type: multipart/form-data; boundary=%@\r\n"
                                  @"Content-Length: %lu\r\nConnection: close\r\n\r\n",
                                  boundary, (unsigned long)mpBody.length]
                                 dataUsingEncoding:NSUTF8StringEncoding]];
            [postReq appendData:mpBody];

            NSData *postResp = k93_loopback_http_exchange(port, postReq);
            NSString *postStr = postResp ? [[NSString alloc] initWithData:postResp encoding:NSUTF8StringEncoding] : @"";
            NSString *uploadedPath = [tmpWifiDir stringByAppendingPathComponent:@"stream-test.fb2.zip"];
            NSData *diskData = [NSData dataWithContentsOfFile:uploadedPath];
            BOOL uploadOK = ([postStr rangeOfString:@"200 OK"].location != NSNotFound &&
                             [diskData isEqualToData:payload]);
            BOOL statsOK = (srv.uploadedFileCount == 1 &&
                            srv.totalUploadedBytes == 81920 &&
                            [srv.recentUploadedFilenames containsObject:@"stream-test.fb2.zip"]);

            /* GET /books */
            NSData *booksReq = [@"GET /books HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            NSData *booksResp = k93_loopback_http_exchange(port, booksReq);
            NSString *booksStr = booksResp ? [[NSString alloc] initWithData:booksResp encoding:NSUTF8StringEncoding] : @"";
            BOOL listOK = ([booksStr rangeOfString:@"stream-test.fb2.zip"].location != NSNotFound &&
                           [booksStr rangeOfString:@"\"format\":\"FB2\""].location != NSNotFound);

            /* GET /books/stream-test.fb2.zip (v0.3.0 streaming download) */
            NSData *dlReq = [@"GET /books/stream-test.fb2.zip HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            NSData *dlResp = k93_loopback_http_exchange(port, dlReq);
            NSString *dlHdr = nil;
            NSData *dlBody = nil;
            BOOL dlOK = (k93_split_http_response(dlResp, &dlHdr, &dlBody) &&
                         [dlHdr rangeOfString:@"200 OK"].location != NSNotFound &&
                         [dlBody isEqualToData:payload]);

            /* GET /books/..%2F..%2Fetc%2Fpasswd -> must be 400 */
            NSData *dlTravReq = [@"GET /books/..%2F..%2Fetc%2Fpasswd HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            NSData *dlTravResp = k93_loopback_http_exchange(port, dlTravReq);
            NSString *dlTravStr = dlTravResp ? [[NSString alloc] initWithData:dlTravResp encoding:NSUTF8StringEncoding] : @"";
            BOOL dlTravBlocked = ([dlTravStr rangeOfString:@"400 Bad Request"].location != NSNotFound);

            /* DELETE /books/..%2F..%2Fetc%2Fpasswd -> must be 400 */
            NSData *travReq = [@"DELETE /books/..%2F..%2Fetc%2Fpasswd HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            NSData *travResp = k93_loopback_http_exchange(port, travReq);
            NSString *travStr = travResp ? [[NSString alloc] initWithData:travResp encoding:NSUTF8StringEncoding] : @"";
            BOOL travBlocked = ([travStr rangeOfString:@"400 Bad Request"].location != NSNotFound);

            /* DELETE /books/stream-test.fb2.zip */
            NSData *delReq = [@"DELETE /books/stream-test.fb2.zip HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            NSData *delResp = k93_loopback_http_exchange(port, delReq);
            NSString *delStr = delResp ? [[NSString alloc] initWithData:delResp encoding:NSUTF8StringEncoding] : @"";
            BOOL delOK = ([delStr rangeOfString:@"200 OK"].location != NSNotFound &&
                          ![fm fileExistsAtPath:uploadedPath]);

            wifiOK = (getOK && uploadOK && statsOK && listOK && dlOK && dlTravBlocked && travBlocked && delOK);
            wifiDetail = [NSString stringWithFormat:@"port=%u get=%d up80KB=%d stats=%d list=%d dl=%d trav400=%d/%d del=%d",
                          (unsigned)port, getOK, uploadOK, statsOK, listOK, dlOK, dlTravBlocked, travBlocked, delOK];
            [srv stop];
        }

        [K93WiFiServer setSavedServerMode:prevMode];
        [K93WiFiServer setSavedPinEnabled:prevPinEnabled];
        [K93WiFiServer setSavedPinCode:prevPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:prevCCEnabled];

        [fm removeItemAtPath:tmpWifiDir error:nil];
        record(wifiOK, @"Wi-Fi Streaming HTTP Server", wifiDetail);
    }

    /* 7b. Control Center Modes (Read-Only, Simple Upload, Full Control, 4-Digit PIN) */
    @autoreleasepool {
        NSString *tmpCCDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_cc_st_%d", getpid()]];
        [fm removeItemAtPath:tmpCCDir error:nil];
        [fm createDirectoryAtPath:tmpCCDir withIntermediateDirectories:YES attributes:nil error:nil];

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevCCEnabled = [reg isModuleEnabled:K93ModuleIdControlCenter];
        K93ServerMode prevMode = [K93WiFiServer savedServerMode];
        BOOL prevPinEnabled = [K93WiFiServer savedPinEnabled];
        NSString *prevPinCode = [K93WiFiServer savedPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:YES];

        K93WiFiServer *ccSrv = [[K93WiFiServer alloc] initWithRootDirectory:tmpCCDir];
        NSError *ccErr = nil;

        /* Mode 1: Read-Only */
        ccSrv.pinEnabled = NO;
        BOOL roStarted = [ccSrv startWithMode:K93ServerModeReadOnly port:0 loopbackOnly:YES error:&ccErr];
        NSInteger roStatusCode = -1, roMutCode = -1;
        NSString *roMutBody = @"";
        if (roStarted && ccSrv.boundPort > 0) {
            usleep(40000);
            roStatusCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/status", nil, nil, nil);
            roMutCode = k93_loopback_http_request(ccSrv.boundPort, @"POST", @"/api/cache/clear", nil, nil, &roMutBody);
            [ccSrv stop];
        }
        BOOL roOK = (roStarted && roStatusCode == 200 && roMutCode == 403);

        /* Mode 2: Simple Upload */
        ccSrv.pinEnabled = NO;
        BOOL suStarted = [ccSrv startWithMode:K93ServerModeSimpleUpload port:0 loopbackOnly:YES error:&ccErr];
        NSInteger suBooksCode = -1, suStatusCode = -1, suModCode = -1;
        NSString *suRootBody = @"";
        NSInteger suRootCode = -1;
        if (suStarted && ccSrv.boundPort > 0) {
            usleep(40000);
            suRootCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/", nil, nil, &suRootBody);
            suBooksCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/books", nil, nil, nil);
            suStatusCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/status", nil, nil, nil);
            suModCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/modules", nil, nil, nil);
            [ccSrv stop];
        }
        BOOL suOK = (suStarted && suRootCode == 200 &&
                     [suRootBody rangeOfString:@"K93Reader Simple Upload"].location != NSNotFound &&
                     suBooksCode == 200 && suStatusCode == 403 && suModCode == 403);

        /* Mode 3: Full Control without PIN */
        ccSrv.pinEnabled = NO;
        BOOL fcStarted = [ccSrv startWithMode:K93ServerModeFullControl port:0 loopbackOnly:YES error:&ccErr];
        NSInteger fcStatusCode = -1, fcModCode = -1;
        if (fcStarted && ccSrv.boundPort > 0) {
            usleep(40000);
            fcStatusCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/status", nil, nil, nil);
            fcModCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/modules", nil, nil, nil);
            [ccSrv stop];
        }
        BOOL fcOK = (fcStarted && fcStatusCode == 200 && fcModCode == 200);

        /* Mode 4: Full Control with 4-digit PIN */
        ccSrv.pinEnabled = YES;
        ccSrv.pinCode = @"4291";
        BOOL pinStarted = [ccSrv startWithMode:K93ServerModeFullControl port:0 loopbackOnly:YES error:&ccErr];
        NSInteger pinNoAuthCode = -1, pinBadCode = -1, pinGoodStatusCode = -1, pinGoodModCode = -1;
        if (pinStarted && ccSrv.boundPort > 0) {
            usleep(40000);
            pinNoAuthCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/status", nil, nil, nil);
            pinBadCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/status",
                                                   @{@"X-K93-Pin": @"0000"}, nil, nil);
            pinGoodStatusCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/status",
                                                          @{@"X-K93-Pin": @"4291"}, nil, nil);
            pinGoodModCode = k93_loopback_http_request(ccSrv.boundPort, @"GET", @"/api/modules",
                                                       @{@"X-K93-Pin": @"4291"}, nil, nil);
            [ccSrv stop];
        }
        BOOL pinOK = (pinStarted && pinNoAuthCode == 401 && pinBadCode == 401 &&
                      pinGoodStatusCode == 200 && pinGoodModCode == 200);

        /* Restore server to Off/previous state cleanly */
        [ccSrv startWithMode:K93ServerModeOff port:0 loopbackOnly:YES error:nil];
        BOOL stoppedClean = !ccSrv.running;
        [K93WiFiServer setSavedServerMode:prevMode];
        [K93WiFiServer setSavedPinEnabled:prevPinEnabled];
        [K93WiFiServer setSavedPinCode:prevPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:prevCCEnabled];

        [fm removeItemAtPath:tmpCCDir error:nil];
        record(roOK && suOK && fcOK && pinOK && stoppedClean,
               @"Control Center 4-Mode & PIN Access Control",
               [NSString stringWithFormat:@"RO=(%ld/%ld) Simple=(%ld/%ld/%ld) Full=(%ld/%ld) PIN=(%ld/%ld/%ld/%ld) cleanStop=%d",
                (long)roStatusCode, (long)roMutCode,
                (long)suBooksCode, (long)suStatusCode, (long)suModCode,
                (long)fcStatusCode, (long)fcModCode,
                (long)pinNoAuthCode, (long)pinBadCode, (long)pinGoodStatusCode, (long)pinGoodModCode,
                stoppedClean]);
    }

    /* 8. PartialMD5 / kosync Payload + Embedded TLS 1.3 Context (Full Mozilla CA) + OPDS Parser */
    @autoreleasepool {
        NSString *hash = [fm fileExistsAtPath:epubPath]
            ? [K93KoSyncClient partialMD5ForFileAtPath:epubPath]
            : nil;
        NSDictionary *payload = [[K93KoSyncClient sharedClient] buildProgressPayloadForDocumentHash:(hash ?: @"00000000000000000000000000000000")
                                                                                     progressString:@"42"
                                                                                         percentage:0.42];
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];

        NSString *tlsDetails = nil;
        BOOL tlsOK = [K93HTTPClient verifyEmbeddedTLSContext:&tlsDetails];
        NSInteger rootCACount = [K93HTTPClient loadedRootCACount];
        BOOL caCountOK = (rootCACount >= 100);

        NSString *sampleOPDS = @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Test OPDS</title>"
            "<entry><title>Guide</title><author><name>K93</name></author>"
            "<link rel=\"http://opds-spec.org/acquisition\" type=\"application/epub+zip\" href=\"/dl/guide.epub\"/>"
            "</entry></feed>";
        K93OPDSFeed *feed = [K93OPDSClient parseFeedData:[sampleOPDS dataUsingEncoding:NSUTF8StringEncoding]
                                                 baseURL:@"http://127.0.0.1:8083/opds"
                                                   error:nil];
        BOOL opdsOK = (feed != nil && feed.entries.count == 1 &&
                       [[feed.entries[0] primaryAcquisitionLink].href isEqualToString:@"http://127.0.0.1:8083/dl/guide.epub"]);

        BOOL netOK = (hash.length == K93_MD5_HEX_LEN && jsonData.length > 20 && tlsOK && caCountOK && opdsOK);
        record(netOK, @"KoSync PartialMD5 & TLS/OPDS",
               [NSString stringWithFormat:@"md5=%@ roots=%ld tls=[%@] opds_entries=%lu",
                hash ?: @"nil", (long)rootCACount, tlsDetails ?: @"", (unsigned long)feed.entries.count]);
    }

    /* 8a. Live Project Gutenberg TLS + All Built-In Free OPDS 1.2 Catalogs over Mbed TLS 3.6.8 */
    @autoreleasepool {
        NSArray<K93OPDSCatalog *> *freeCatalogs = [K93OPDSClient defaultFreeCatalogs];
        BOOL foundGutenberg = NO;
        K93OPDSClient *opdsClient = [K93OPDSClient sharedClient];

        for (K93OPDSCatalog *cat in freeCatalogs) {
            if ([cat.urlString.lowercaseString rangeOfString:@"gutenberg.org"].location != NSNotFound) {
                foundGutenberg = YES;
            }
            __block BOOL done = NO;
            __block K93OPDSFeed *liveFeed = nil;
            __block NSError *liveErr = nil;
            CFTimeInterval t0 = CACurrentMediaTime();
            [opdsClient fetchFeedAtURL:cat.urlString
                              username:nil
                              password:nil
                            completion:^(K93OPDSFeed *feed, NSError *error) {
                liveFeed = feed;
                liveErr = error;
                done = YES;
            }];
            BOOL finished = k93_wait_on_main_runloop(^BOOL { return done; }, 30.0);
            double ms = (CACurrentMediaTime() - t0) * 1000.0;
            BOOL ok = (finished && liveErr == nil && liveFeed != nil && liveFeed.entries.count > 0);
            NSString *checkName = [NSString stringWithFormat:@"Live OPDS TLS (%@)", cat.name ?: cat.urlString];
            NSString *detail = ok
                ? [NSString stringWithFormat:@"HTTP 200 entries=%lu title='%@' ms=%.0f url=%@",
                   (unsigned long)liveFeed.entries.count, liveFeed.title ?: @"", ms, cat.urlString]
                : [NSString stringWithFormat:@"finished=%d entries=%lu ms=%.0f err=%@ url=%@",
                   finished, (unsigned long)liveFeed.entries.count, ms,
                   liveErr.localizedDescription ?: @"timeout", cat.urlString];
            record(ok, checkName, detail);
        }

        record(freeCatalogs.count >= 1 && foundGutenberg,
               @"Built-In Free OPDS Defaults (incl. Project Gutenberg)",
               [NSString stringWithFormat:@"count=%lu hasGutenberg=%@",
                (unsigned long)freeCatalogs.count, foundGutenberg ? @"YES" : @"NO"]);
    }
    k93_print_rss_checkpoint("After Live OPDS TLS checks");

    /* 8b. Live Dictionary Lookup + Offline SQLite dictionary_cache Hit */
    @autoreleasepool {
        NSString *dictDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"k93_dict_st_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, dictDBPath);

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevDictEnabled = [reg isModuleEnabled:K93ModuleIdDictionary];
        [reg setModule:K93ModuleIdDictionary enabled:YES];

        NSError *dictDBErr = nil;
        K93Database *dictDB = [[K93Database alloc] initWithPath:dictDBPath error:&dictDBErr];
        K93DictionaryService *dictSvc = dictDB ? [[K93DictionaryService alloc] initWithDatabase:dictDB] : nil;

        BOOL langDetectOK = ([[K93DictionaryService detectLanguageForWord:@"reader"] isEqualToString:@"en"] &&
                             [[K93DictionaryService detectLanguageForWord:@"ksi\u0105\u017cka"] isEqualToString:@"pl"] &&
                             [[K93DictionaryService detectLanguageForWord:@"\u043a\u043d\u0438\u0433\u0430"] isEqualToString:@"ru"]);

        __block BOOL done1 = NO;
        __block K93DictionaryEntry *entry1 = nil;
        __block NSError *err1 = nil;
        CFTimeInterval t0 = CACurrentMediaTime();
        [dictSvc lookupWord:@"book" language:@"en" completion:^(K93DictionaryEntry *entry, NSError *error) {
            entry1 = entry;
            err1 = error;
            done1 = YES;
        }];
        BOOL fin1 = k93_wait_on_main_runloop(^BOOL { return done1; }, 25.0);
        double liveMs = (CACurrentMediaTime() - t0) * 1000.0;
        BOOL liveOK = (fin1 && err1 == nil && entry1 != nil && entry1.meanings.count > 0 &&
                       !entry1.fromCache && dictSvc.cachedEntryCount >= 1);

        __block BOOL done2 = NO;
        __block K93DictionaryEntry *entry2 = nil;
        __block NSError *err2 = nil;
        CFTimeInterval t1 = CACurrentMediaTime();
        [dictSvc lookupWord:@"book" language:@"en" completion:^(K93DictionaryEntry *entry, NSError *error) {
            entry2 = entry;
            err2 = error;
            done2 = YES;
        }];
        BOOL fin2 = k93_wait_on_main_runloop(^BOOL { return done2; }, 5.0);
        double cacheMs = (CACurrentMediaTime() - t1) * 1000.0;
        K93DictionaryEntry *syncCached = [dictSvc cachedEntryForWord:@"book" language:@"en"];
        BOOL cacheOK = (fin2 && err2 == nil && entry2 != nil && entry2.fromCache &&
                        entry2.meanings.count > 0 && syncCached != nil);

        [dictDB close];
        k93_remove_sqlite_files(fm, dictDBPath);
        [reg setModule:K93ModuleIdDictionary enabled:prevDictEnabled];

        record(langDetectOK && liveOK && cacheOK,
               @"Live Dictionary HTTPS & SQLite Offline Cache",
               [NSString stringWithFormat:@"word='book' src=%@ meanings=%lu live_ms=%.0f cacheHit=%d cache_ms=%.1f langDetect=%d%@",
                entry1.source ?: @"none",
                (unsigned long)entry1.meanings.count,
                liveMs,
                cacheOK,
                cacheMs,
                langDetectOK,
                err1 ? [NSString stringWithFormat:@" err=%@", err1.localizedDescription] : @""]);
    }

    /* 8c. K93ModuleRegistry Toggle Verification (disable -> reject -> re-enable & restore) */
    @autoreleasepool {
        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL countOK = (reg.formatModules.count == 11 &&
                        reg.featureModules.count == 4 &&
                        reg.allModules.count == 15);
        BOOL prevMobi = [reg isModuleEnabled:K93ModuleIdMOBI];

        BOOL disOK = [reg setModule:K93ModuleIdMOBI enabled:NO] &&
                     ![reg isModuleEnabled:K93ModuleIdMOBI] &&
                     ![reg isFileExtensionEnabled:@"mobi"] &&
                     ![reg isFilePathEnabled:@"/tmp/sample.mobi"] &&
                     ![reg isBookFormatEnabled:K93BookFormatMOBI] &&
                     ![[reg enabledExtensions] containsObject:@"mobi"];

        BOOL reEnOK = [reg setModule:K93ModuleIdMOBI enabled:YES] &&
                      [reg isModuleEnabled:K93ModuleIdMOBI] &&
                      [reg isFileExtensionEnabled:@"mobi"] &&
                      [reg isFilePathEnabled:@"/tmp/sample.mobi"] &&
                      [reg isBookFormatEnabled:K93BookFormatMOBI] &&
                      [[reg enabledExtensions] containsObject:@"mobi"];

        [reg setModule:K93ModuleIdMOBI enabled:prevMobi];
        BOOL restoredOK = ([reg isModuleEnabled:K93ModuleIdMOBI] == prevMobi);

        record(countOK && disOK && reEnOK && restoredOK,
               @"K93ModuleRegistry Toggle & Extension Filter",
               [NSString stringWithFormat:@"formats=%lu features=%lu disableReject=%d reEnable=%d restored=%d",
                (unsigned long)reg.formatModules.count,
                (unsigned long)reg.featureModules.count,
                disOK, reEnOK, restoredOK]);
    }

    /* 8d. Real Audiobook Verification (strictly read-only on first discovered .m4b in library) */
    @autoreleasepool {
        NSMutableArray<NSString *> *searchDirs = [NSMutableArray array];
        [searchDirs addObject:K93DefaultLibraryDirectory];
        if (rootDir.length > 0 && ![searchDirs containsObject:rootDir]) {
            [searchDirs addObject:rootDir];
        }
        if (realBooksDir.length > 0 && ![searchDirs containsObject:realBooksDir]) {
            [searchDirs addObject:realBooksDir];
        }

        NSString *audioPath = nil;
        for (NSString *dir in searchDirs) {
            NSArray<NSString *> *entries = [[fm contentsOfDirectoryAtPath:dir error:nil]
                                            sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
            for (NSString *entry in entries) {
                if ([entry hasPrefix:@"."]) continue;
                if ([entry.pathExtension.lowercaseString isEqualToString:@"m4b"]) {
                    NSString *cand = [dir stringByAppendingPathComponent:entry];
                    BOOL isDir = NO;
                    if ([fm fileExistsAtPath:cand isDirectory:&isDir] && !isDir) {
                        audioPath = cand;
                        break;
                    }
                }
            }
            if (audioPath) break;
        }

        if (!audioPath) {
            record(NO, @"Real Audiobook (.m4b Read-Only)",
                   [NSString stringWithFormat:@"No .m4b audiobook found in %@", K93DefaultLibraryDirectory]);
        } else {
            CFTimeInterval t0 = CACurrentMediaTime();
            K93AudiobookDocument *adoc = [[K93AudiobookDocument alloc] initWithFilePath:audioPath loadArtwork:YES];
            double openMs = (CACurrentMediaTime() - t0) * 1000.0;

            uint64_t curA = 0, machPeakA = 0, ruPeakA = 0;
            k93_query_rss_bytes(&curA, &machPeakA, &ruPeakA);
            uint64_t peakA = (machPeakA > ruPeakA) ? machPeakA : ruPeakA;
            double peakAMB = (double)peakA / (1024.0 * 1024.0);
            double curAMB = (double)curA / (1024.0 * 1024.0);

            NSString *firstChTitle = (adoc.chapters.count > 0) ? (adoc.chapters[0].title ?: @"") : @"";
            BOOL audioOK = (adoc != nil &&
                            adoc.durationSeconds > 0.0 &&
                            adoc.title.length > 0 &&
                            adoc.chapters.count > 0 &&
                            peakAMB < 28.0);
            record(audioOK, @"Real Audiobook (.m4b Read-Only)",
                   [NSString stringWithFormat:@"title='%@' author='%@' dur=%@ (%.1fs) chapters=%lu ch0='%@' art=%luKB open_ms=%.1f cur_rss=%.2fMB peak_rss=%.2fMB",
                    adoc.title ?: @"",
                    adoc.author ?: @"",
                    K93FormatDurationSeconds(adoc.durationSeconds),
                    adoc.durationSeconds,
                    (unsigned long)adoc.chapters.count,
                    firstChTitle,
                    (unsigned long)(adoc.artworkData.length / 1024),
                    openMs,
                    curAMB,
                    peakAMB]);
        }
    }
    k93_print_rss_checkpoint("After Real Audiobook (.m4b)");

    /* 8b. Sample EPUB Cold-Open vs Warm-Open Page 1 Latency */
    if ([fm fileExistsAtPath:epubPath]) {
        @autoreleasepool {
            NSString *sampleBenchPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                         [NSString stringWithFormat:@"k93_sample_bench_%d.sqlite", getpid()]];
            k93_remove_sqlite_files(fm, sampleBenchPath);
            K93Database *sampleDB = [[K93Database alloc] initWithPath:sampleBenchPath error:nil];
            double coldMs = 0.0, warmMs = 0.0;
            BOOL warmHit = NO;
            NSInteger chs = 0, pgs = 0;
            NSUInteger ch0Chars = 0;
            CGSize rsz = CGSizeZero;
            NSString *title = nil, *errStr = nil;
            BOOL benchOK = sampleDB && k93_benchmark_text_book_open(epubPath, K93BookFormatEPUB, sampleDB,
                                                                    &coldMs, &warmMs, &warmHit,
                                                                    &chs, &pgs, &ch0Chars, &rsz, &title, &errStr);
            BOOL latencyOK = (benchOK && coldMs < 250.0 && warmMs < 80.0);
            record(latencyOK, @"Sample EPUB Lazy Cold/Warm Page 1",
                   [NSString stringWithFormat:@"cold_p1_ms=%.1f (<250) warm_p1_ms=%.1f (<80) cache_hit=%@ ch=%ld pages=%ld render=%.0fx%.0f%@",
                    coldMs, warmMs, warmHit ? @"YES" : @"NO", (long)chs, (long)pgs, rsz.width, rsz.height,
                    errStr ? [NSString stringWithFormat:@" err=%@", errStr] : @""]);
            [sampleDB close];
            k93_remove_sqlite_files(fm, sampleBenchPath);
        }
    }
    k93_print_rss_checkpoint("After core self-tests");

    /* 9. Real-World Multi-Format Library Verification (--real-books-dir / --test-dir) */
    if (realBooksDir.length > 0) {
        printf("\n--- Real-World v0.4.0 Latency & Multi-Format Verification (%s) ---\n", realBooksDir.UTF8String);
        fflush(stdout);

        NSString *benchDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"k93_real_bench_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, benchDBPath);
        K93Database *benchDB = [[K93Database alloc] initWithPath:benchDBPath error:nil];

        NSArray<NSString *> *rawEntries = [fm contentsOfDirectoryAtPath:realBooksDir error:nil];
        NSArray<NSString *> *sorted = [rawEntries sortedArrayUsingSelector:@selector(localizedStandardCompare:)];

        NSMutableDictionary<NSNumber *, NSMutableArray<NSString *> *> *byFormat = [NSMutableDictionary dictionary];
        for (NSString *entry in sorted) {
            if ([entry hasPrefix:@"."]) continue;
            NSString *fullPath = [realBooksDir stringByAppendingPathComponent:entry];
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:fullPath isDirectory:&isDir] || isDir) continue;
            K93BookFormat fmt = K93BookFormatFromPath(fullPath);
            if (fmt == K93BookFormatUnknown) continue;
            NSMutableArray<NSString *> *arr = byFormat[@(fmt)];
            if (!arr) {
                arr = [NSMutableArray array];
                byFormat[@(fmt)] = arr;
            }
            [arr addObject:fullPath];
        }

        if (byFormat.count == 0) {
            record(NO, @"Real Books Directory", [NSString stringWithFormat:@"No supported books found in %@", realBooksDir]);
        }

        const K93BookFormat formatOrder[] = {
            K93BookFormatPDF,
            K93BookFormatDjVu,
            K93BookFormatFB2,
            K93BookFormatMOBI,
            K93BookFormatRTF,
            K93BookFormatHTML,
            K93BookFormatDOCX,
            K93BookFormatEPUB,
            K93BookFormatCBZ,
            K93BookFormatMD,
            K93BookFormatTXT,
            K93BookFormatM4B,
            K93BookFormatMP3
        };

        for (size_t fi = 0; fi < sizeof(formatOrder) / sizeof(formatOrder[0]); fi++) {
            K93BookFormat fmt = formatOrder[fi];
            NSArray<NSString *> *files = byFormat[@(fmt)];
            if (files.count == 0) continue;

            for (NSString *path in files) {
                @autoreleasepool {
                    NSString *fname = path.lastPathComponent;
                    NSString *tag = [NSString stringWithFormat:@"Real %@ (%@)",
                                     K93BookFormatBadgeTitle(fmt), fname];

                    if (fmt == K93BookFormatPDF) {
                        CFTimeInterval t0 = CACurrentMediaTime();
                        K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:path];
                        CGRect crop = pdf ? [pdf autoCropBoxForPage:0 mode:K93PDFCropModeAutoCrop] : CGRectZero;
                        UIImage *p0 = pdf ? [pdf renderPage:0 targetSize:CGSizeMake(500.0, 650.0) scale:1.0
                                                   cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay] : nil;
                        double coldMs = (CACurrentMediaTime() - t0) * 1000.0;

                        NSString *preheatDetail = nil;
                        BOOL preheatOK = k93_verify_pdf_preheat_lru(pdf, &preheatDetail);
                        [pdf clearCache];

                        NSMutableString *pdfLog = [NSMutableString string];
                        BOOL tileOK = [K93TiledPDFView runSharpZoomSelfTestForPDFAtPath:path log:pdfLog];
                        NSString *cleanLog = [[pdfLog stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                              stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
                        BOOL ok = (pdf != nil && pdf.pageCount >= 1 && !CGRectIsEmpty(crop) &&
                                   p0 != nil && preheatOK && tileOK);
                        record(ok, tag,
                               [NSString stringWithFormat:@"pages=%ld cold_p1_ms=%.1f crop=%.0fx%.0f preheat=[%@] tile=[%@]",
                                (long)(pdf ? pdf.pageCount : 0), coldMs, crop.size.width, crop.size.height,
                                preheatDetail ?: @"", cleanLog]);

                    } else if (fmt == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
                        NSMutableString *djvuLog = [NSMutableString string];
                        CFTimeInterval t0 = CACurrentMediaTime();
                        BOOL baseOK = [K93DjVuDocument runSelfTestForDjVuAtPath:path log:djvuLog];
                        double elapsedMs = (CACurrentMediaTime() - t0) * 1000.0;

                        K93DjVuDocument *djvu = [[K93DjVuDocument alloc] initWithFilePath:path];
                        NSString *preheatDetail = nil;
                        BOOL preheatOK = k93_verify_djvu_preheat_lru(djvu, &preheatDetail);
                        [djvu clearCache];

                        NSString *cleanLog = [[djvuLog stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                              stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
                        record(baseOK && preheatOK, tag,
                               [NSString stringWithFormat:@"elapsed_ms=%.1f preheat=[%@] detail=[%@]",
                                elapsedMs, preheatDetail ?: @"", cleanLog.length > 0 ? cleanLog : @"done"]);
#else
                        record(NO, tag, @"Built without HAVE_DJVULIBRE=1");
#endif

                    } else if (fmt == K93BookFormatCBZ) {
                        CFTimeInterval t0 = CACurrentMediaTime();
                        K93CBZDocument *cbz = [[K93CBZDocument alloc] initWithFilePath:path];
                        UIImage *img = cbz ? [cbz imageForPage:0 targetPixelSize:CGSizeMake(400.0, 600.0) autoCrop:YES] : nil;
                        double coldMs = (CACurrentMediaTime() - t0) * 1000.0;
                        BOOL ok = (cbz != nil && cbz.pageCount >= 1 && img != nil);
                        record(ok, tag,
                               [NSString stringWithFormat:@"pages=%ld cold_p1_ms=%.1f img=%.0fx%.0f",
                                (long)(cbz ? cbz.pageCount : 0), coldMs, img.size.width, img.size.height]);
                        [cbz clearCache];

                    } else if (K93BookFormatIsAudiobook(fmt)) {
                        CFTimeInterval t0 = CACurrentMediaTime();
                        K93AudiobookDocument *adoc = [[K93AudiobookDocument alloc] initWithFilePath:path loadArtwork:YES];
                        double openMs = (CACurrentMediaTime() - t0) * 1000.0;
                        BOOL ok = (adoc != nil && adoc.durationSeconds > 0.0 && adoc.title.length > 0);
                        NSString *firstCh = (adoc.chapters.count > 0) ? (adoc.chapters[0].title ?: @"") : @"";
                        record(ok, tag,
                               [NSString stringWithFormat:@"title='%@' dur=%@ chapters=%lu ch0='%@' art=%luKB open_ms=%.1f",
                                adoc.title ?: @"",
                                K93FormatDurationSeconds(adoc.durationSeconds),
                                (unsigned long)adoc.chapters.count,
                                firstCh,
                                (unsigned long)(adoc.artworkData.length / 1024),
                                openMs]);

                    } else {
                        double coldMs = 0.0, warmMs = 0.0;
                        BOOL warmHit = NO;
                        NSInteger chCount = 0, pageCount = 0;
                        NSUInteger ch0Chars = 0;
                        CGSize renderSz = CGSizeZero;
                        NSString *title = nil, *errStr = nil;

                        BOOL benchOK = benchDB && k93_benchmark_text_book_open(path, fmt, benchDB,
                                                                               &coldMs, &warmMs, &warmHit,
                                                                               &chCount, &pageCount, &ch0Chars,
                                                                               &renderSz, &title, &errStr);
                        BOOL latencyOK = (benchOK && coldMs < 250.0 && warmMs < 80.0);
                        record(latencyOK, tag,
                               [NSString stringWithFormat:@"title='%@' ch=%ld ch0_chars=%lu pages=%ld cold_p1_ms=%.1f (<250) warm_p1_ms=%.1f (<80) cache_hit=%@ render=%.0fx%.0f%@",
                                title ?: @"",
                                (long)chCount,
                                (unsigned long)ch0Chars,
                                (long)pageCount,
                                coldMs,
                                warmMs,
                                warmHit ? @"YES" : @"NO",
                                renderSz.width, renderSz.height,
                                errStr ? [NSString stringWithFormat:@" err=%@", errStr] : @""]);
                    }
                }
            }

            NSString *rssLabel = [NSString stringWithFormat:@"After Real %@", K93BookFormatBadgeTitle(fmt)];
            k93_print_rss_checkpoint(rssLabel.UTF8String);
        }

        [benchDB close];
        k93_remove_sqlite_files(fm, benchDBPath);
    }

    /* 10. Real Peak RSS Telemetry via Mach task_info + getrusage (< 28 MB budget for v0.4.0) */
    uint64_t curRSS = 0, machPeakRSS = 0, ruPeakRSS = 0;
    k93_query_rss_bytes(&curRSS, &machPeakRSS, &ruPeakRSS);
    uint64_t peakBytes = (machPeakRSS > ruPeakRSS) ? machPeakRSS : ruPeakRSS;
    double curMB = (double)curRSS / (1024.0 * 1024.0);
    double machPeakMB = (double)machPeakRSS / (1024.0 * 1024.0);
    double ruPeakMB = (double)ruPeakRSS / (1024.0 * 1024.0);
    double peakMB = (double)peakBytes / (1024.0 * 1024.0);
    double budgetMB = 28.0;
    BOOL rssOK = (peakBytes > 0 && peakMB < budgetMB);
    record(rssOK,
           [NSString stringWithFormat:@"Peak RSS Memory Budget (<%.0f MB)", budgetMB],
           [NSString stringWithFormat:@"current=%.2f MB mach_peak=%.2f MB rusage_peak=%.2f MB",
            curMB, machPeakMB, ruPeakMB]);

    printf("SUMMARY: passed=%d failed=%d peak_rss_mb=%.2f\n", passed, failed, peakMB);
    fflush(stdout);
    return (failed == 0) ? 0 : 1;
}

+ (int)runWiFiServerModeWithBooksDir:(nullable NSString *)booksDir
                                port:(uint16_t)port
                        serveSeconds:(NSInteger)serveSeconds {
    NSString *rootDir = booksDir.length > 0 ? booksDir : K93DefaultLibraryDirectory;
    gK93StopServerFlag = 0;
    signal(SIGINT, k93_handle_stop_signal);
    signal(SIGTERM, k93_handle_stop_signal);

    K93WiFiServer *srv = [[K93WiFiServer alloc] initWithRootDirectory:rootDir];
    srv.pinEnabled = NO;
    NSError *err = nil;
    if (![srv startWithMode:K93ServerModeFullControl port:port loopbackOnly:NO error:&err]) {
        fprintf(stderr, "WIFI_SERVER_ERROR: %s\n", (err.localizedDescription ?: @"failed").UTF8String);
        return 1;
    }

    printf("WIFI_SERVER_READY port=%u dir=%s url=%s\n",
           (unsigned)srv.boundPort, rootDir.UTF8String, [srv serverURLString].UTF8String);
    fflush(stdout);

    NSInteger limit = (serveSeconds > 0) ? serveSeconds : 30;
    for (NSInteger i = 0; i < limit * 10 && !gK93StopServerFlag; i++) {
        usleep(100000);
    }

    [srv stop];
    printf("WIFI_SERVER_STOPPED\n");
    fflush(stdout);
    return 0;
}

@end
