#import "K93SelfTest.h"

#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <mach/mach.h>
#import <sys/resource.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <signal.h>
#import <unistd.h>

#import "K93BookModel.h"
#import "K93Database.h"
#import "K93LibraryManager.h"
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

static NSUInteger k93_document_total_chars(K93TextDocument *doc) {
    NSUInteger total = 0;
    for (K93TextChapter *ch in doc.chapters) {
        for (K93TextBlock *blk in ch.blocks) {
            total += blk.text.length;
        }
    }
    return total;
}

static BOOL k93_paginate_and_render_text_doc(K93TextDocument *doc,
                                             NSInteger *outPages,
                                             CGSize *outRenderSize) {
    if (outPages) *outPages = 0;
    if (outRenderSize) *outRenderSize = CGSizeZero;
    if (!doc || doc.chapters.count == 0) return NO;

    @autoreleasepool {
        K93CoreTextPaginator *pag = [[K93CoreTextPaginator alloc] initWithDocument:doc];
        K93BookSettings *st = [K93BookSettings defaultSettingsForBookId:99];
        st.fontSize = 18.0;
        st.themeMode = K93ThemeModeDay;
        K93TextLayoutConfig *cfg = [K93TextLayoutConfig configFromSettings:st
                                                              viewportSize:CGSizeMake(768.0, 960.0)];
        [[K93Theme themeForMode:K93ThemeModeDay] applyToTextLayoutConfig:cfg];
        [pag paginateWithConfig:cfg];

        NSInteger pages = pag.totalPageCount;
        UIImage *img = (pages > 0) ? [pag renderPageToImageAtIndex:0 scale:1.0 highlights:@[]] : nil;
        if (outPages) *outPages = pages;
        if (outRenderSize && img) *outRenderSize = img.size;
        [pag clearCaches];
        return (pages >= 1 && img != nil && img.size.width > 100.0 && img.size.height > 100.0);
    }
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

    printf("=== K93Reader v0.2.0 On-Device Silicon Self-Test ===\n");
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

    /* 4. PDF Loading + Smart Auto-Margin-Crop + Night LUT + 4x CATiledLayer Sharp Zoom */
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
            [pdf clearCache];

            NSMutableString *tileLog = [NSMutableString string];
            BOOL tileOK = [K93TiledPDFView runSharpZoomSelfTestForPDFAtPath:pdfPath log:tileLog];
            NSString *cleanLog = [[tileLog stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                  stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
            record(tileOK, @"PDF 4x CATiledLayer Sharp Zoom (sample)", cleanLog.length > 0 ? cleanLog : @"done");
        }
    }
    k93_print_rss_checkpoint("After sample PDF + CATiledLayer");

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
        [fm removeItemAtPath:tmpDBPath error:nil];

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
        [fm removeItemAtPath:tmpDBPath error:nil];
        [fm removeItemAtPath:[tmpDBPath stringByAppendingString:@"-wal"] error:nil];
        [fm removeItemAtPath:[tmpDBPath stringByAppendingString:@"-shm"] error:nil];
        record(dbOK, @"SQLite3 Database CRUD", detail);
    }

    /* 7. Live Wi-Fi HTTP Server (Loopback GET / + 80 KB Streaming POST /upload + GET /books + DELETE) */
    @autoreleasepool {
        NSString *tmpWifiDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"k93_wifi_st_%d", getpid()]];
        [fm removeItemAtPath:tmpWifiDir error:nil];
        [fm createDirectoryAtPath:tmpWifiDir withIntermediateDirectories:YES attributes:nil error:nil];

        K93WiFiServer *srv = [[K93WiFiServer alloc] initWithRootDirectory:tmpWifiDir];
        NSError *srvErr = nil;
        BOOL started = [srv startOnPort:wifiPort loopbackOnly:YES error:&srvErr];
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
                          [getStr rangeOfString:@"K93Reader Wi-Fi Transfer"].location != NSNotFound &&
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

            /* GET /books */
            NSData *booksReq = [@"GET /books HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
            NSData *booksResp = k93_loopback_http_exchange(port, booksReq);
            NSString *booksStr = booksResp ? [[NSString alloc] initWithData:booksResp encoding:NSUTF8StringEncoding] : @"";
            BOOL listOK = ([booksStr rangeOfString:@"stream-test.fb2.zip"].location != NSNotFound &&
                           [booksStr rangeOfString:@"\"format\":\"FB2\""].location != NSNotFound);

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

            wifiOK = (getOK && uploadOK && listOK && travBlocked && delOK);
            wifiDetail = [NSString stringWithFormat:@"port=%u get=%d upload80KB_fb2zip=%d list=%d trav400=%d del=%d",
                          (unsigned)port, getOK, uploadOK, listOK, travBlocked, delOK];
            [srv stop];
        }

        [fm removeItemAtPath:tmpWifiDir error:nil];
        record(wifiOK, @"Wi-Fi Streaming HTTP Server", wifiDetail);
    }

    /* 8. PartialMD5 / kosync Payload + Embedded TLS 1.3 Context + OPDS Parser */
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

        BOOL netOK = (hash.length == K93_MD5_HEX_LEN && jsonData.length > 20 && tlsOK && opdsOK);
        record(netOK, @"KoSync PartialMD5 & TLS/OPDS",
               [NSString stringWithFormat:@"md5=%@ tls=[%@] opds_entries=%lu",
                hash ?: @"nil", tlsDetails ?: @"", (unsigned long)feed.entries.count]);
    }
    k93_print_rss_checkpoint("After core self-tests");

    /* 9. Real-World Multi-Format Library Verification (--real-books-dir) */
    if (realBooksDir.length > 0) {
        printf("\n--- Real-World 10-Format Corpus Verification (%s) ---\n", realBooksDir.UTF8String);
        fflush(stdout);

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
            K93BookFormatTXT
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
                        K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:path];
                        CGRect crop = pdf ? [pdf autoCropBoxForPage:0 mode:K93PDFCropModeAutoCrop] : CGRectZero;
                        NSMutableString *pdfLog = [NSMutableString string];
                        BOOL tileOK = [K93TiledPDFView runSharpZoomSelfTestForPDFAtPath:path log:pdfLog];
                        NSString *cleanLog = [[pdfLog stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                              stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
                        BOOL ok = (pdf != nil && pdf.pageCount >= 1 && !CGRectIsEmpty(crop) && tileOK);
                        record(ok, tag,
                               [NSString stringWithFormat:@"pages=%ld crop=%.0fx%.0f tile=[%@]",
                                (long)(pdf ? pdf.pageCount : 0), crop.size.width, crop.size.height, cleanLog]);
                        [pdf clearCache];

                    } else if (fmt == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
                        NSMutableString *djvuLog = [NSMutableString string];
                        BOOL ok = [K93DjVuDocument runSelfTestForDjVuAtPath:path log:djvuLog];
                        NSString *cleanLog = [[djvuLog stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                              stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
                        record(ok, tag, cleanLog.length > 0 ? cleanLog : @"done");
#else
                        record(NO, tag, @"Built without HAVE_DJVULIBRE=1");
#endif

                    } else if (fmt == K93BookFormatCBZ) {
                        K93CBZDocument *cbz = [[K93CBZDocument alloc] initWithFilePath:path];
                        UIImage *img = cbz ? [cbz imageForPage:0 targetPixelSize:CGSizeMake(400.0, 600.0) autoCrop:YES] : nil;
                        BOOL ok = (cbz != nil && cbz.pageCount >= 1 && img != nil);
                        record(ok, tag,
                               [NSString stringWithFormat:@"pages=%ld img=%.0fx%.0f",
                                (long)(cbz ? cbz.pageCount : 0), img.size.width, img.size.height]);
                        [cbz clearCache];

                    } else {
                        NSError *err = nil;
                        NSData *coverData = nil;
                        NSDictionary *meta = nil;
                        K93TextDocument *doc = nil;

                        if (fmt == K93BookFormatFB2) {
                            meta = [K93FB2Parser extractMetadataAtPath:path coverData:&coverData];
                            doc = [K93FB2Parser parseFB2AtPath:path error:&err];
                        } else if (fmt == K93BookFormatMOBI) {
                            meta = [K93MOBIParser extractMetadataAtPath:path coverData:&coverData];
                            doc = [K93MOBIParser parseMOBIAtPath:path error:&err];
                        } else if (fmt == K93BookFormatRTF) {
                            meta = [K93RTFParser extractMetadataAtPath:path coverData:&coverData];
                            doc = [K93RTFParser parseRTFAtPath:path error:&err];
                        } else if (fmt == K93BookFormatHTML) {
                            meta = [K93HTMLParser extractMetadataAtPath:path coverData:&coverData];
                            doc = [K93HTMLParser parseHTMLAtPath:path error:&err];
                        } else if (fmt == K93BookFormatDOCX) {
                            meta = [K93DOCXParser extractMetadataAtPath:path coverData:&coverData];
                            doc = [K93DOCXParser parseDOCXAtPath:path error:&err];
                        } else if (fmt == K93BookFormatEPUB) {
                            meta = [K93EPUBParser extractMetadataAtPath:path coverData:&coverData];
                            doc = [K93EPUBParser parseEPUBAtPath:path error:&err];
                        } else if (fmt == K93BookFormatMD) {
                            doc = [K93MarkupParser parseMarkdownAtPath:path error:&err];
                        } else {
                            doc = [K93MarkupParser parsePlainTextAtPath:path error:&err];
                        }

                        NSUInteger chars = doc ? k93_document_total_chars(doc) : 0;
                        NSInteger pages = 0;
                        CGSize renderSz = CGSizeZero;
                        BOOL pagOK = (doc != nil && chars > 0)
                            ? k93_paginate_and_render_text_doc(doc, &pages, &renderSz)
                            : NO;
                        BOOL ok = (doc != nil && doc.chapters.count >= 1 && chars >= 20 && pagOK);
                        NSString *title = doc.title.length > 0 ? doc.title : (meta[@"title"] ?: @"");
                        record(ok, tag,
                               [NSString stringWithFormat:@"title='%@' ch=%lu chars=%lu pages=%ld render=%.0fx%.0f cover=%luB%@",
                                title,
                                (unsigned long)doc.chapters.count,
                                (unsigned long)chars,
                                (long)pages,
                                renderSz.width, renderSz.height,
                                (unsigned long)coverData.length,
                                err ? [NSString stringWithFormat:@" err=%@", err.localizedDescription] : @""]);
                    }
                }
            }

            NSString *rssLabel = [NSString stringWithFormat:@"After Real %@", K93BookFormatBadgeTitle(fmt)];
            k93_print_rss_checkpoint(rssLabel.UTF8String);
        }
    }

    /* 10. Real Peak RSS Telemetry via Mach task_info + getrusage */
    uint64_t curRSS = 0, machPeakRSS = 0, ruPeakRSS = 0;
    k93_query_rss_bytes(&curRSS, &machPeakRSS, &ruPeakRSS);
    uint64_t peakBytes = (machPeakRSS > ruPeakRSS) ? machPeakRSS : ruPeakRSS;
    double curMB = (double)curRSS / (1024.0 * 1024.0);
    double machPeakMB = (double)machPeakRSS / (1024.0 * 1024.0);
    double ruPeakMB = (double)ruPeakRSS / (1024.0 * 1024.0);
    double peakMB = (double)peakBytes / (1024.0 * 1024.0);
    double budgetMB = (realBooksDir.length > 0) ? 55.0 : 45.0;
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
    NSError *err = nil;
    if (![srv startOnPort:port loopbackOnly:NO error:&err]) {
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
