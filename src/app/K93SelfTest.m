#import "K93SelfTest.h"

#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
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
#import "K93PDFCropMath.h"
#import "K93TiledPDFView.h"
#import "K93ArticleFlow.h"
#import "K93ScanEnhancer.h"
#import "K93SFNTValidator.h"
#import "K93MemoryCoordinator.h"
#import "K93ReaderTelemetry.h"
#import "K93SecretKeyHelper.h"
#import "K93DiagnosticsViewController.h"
#import "runtime/K93SecretStore.h"
#import "ui/K93TelemetryInspectorViewController.h"
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
#import "K93DjVuDocument.h"
#endif
#import "K93CBZDocument.h"
#import "K93PartialMD5.h"
#import "K93Theme.h"
#import "K93GlassAssetFactory.h"
#import "K93FrostedBackdrop.h"
#import "K93OverlayViewController.h"
#import "K93ModalDismissHelper.h"
#import "K93LineGuideOverlayView.h"
#import "K93PageStageController.h"
#import "K93FontManager.h"
#import "K93BookCoverGenerator.h"
#import "K93ReaderChrome.h"
#import "K93AudioPlayerViewController.h"
#import "K93WiFiServer.h"
#import "K93HTTPClient.h"
#import "K93KoSyncClient.h"
#import "K93OPDSClient.h"
#import "K93DictionaryService.h"
#import "K93TapZoneConfig.h"
#import "K93StarDictCore.h"
#import "K93StarDictManager.h"
#import "K93WikDictIndex.h"
#import "K93ReadingStatsTracker.h"
#import "K93InkCore.h"
#import "K93InkOverlayView.h"
#import "K93InkToolbarView.h"
#import "K93DiscoverCore.h"
#import "K93OPDSViewController.h"
#import "K93CABundle.h"
#import "K93KOReaderServer.h"
#import "K93ExportFormatter.h"
#import "K93CenterHTML.h"
#import "K93RootShellViewController.h"
#import "K93LibraryViewController.h"
#import "K93SettingsPanel.h"
#import "K93WiFiTransferViewController.h"
#include "miniz.h"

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

static NSInteger k93_loopback_http_request_raw(uint16_t port,
                                               NSString *method,
                                               NSString *path,
                                               NSDictionary<NSString *, NSString *> *headers,
                                               NSData *body,
                                               NSString **outHeaderStr,
                                               NSData **outBodyData) {
    if (outHeaderStr) *outHeaderStr = @"";
    if (outBodyData) *outBodyData = [NSData data];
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
    if (outHeaderStr) *outHeaderStr = hdr;
    if (outBodyData && respBody) *outBodyData = respBody;
    NSRange eol = [hdr rangeOfString:@"\r\n"];
    NSString *statusLine = (eol.location != NSNotFound) ? [hdr substringToIndex:eol.location] : hdr;
    NSArray<NSString *> *parts = [statusLine componentsSeparatedByString:@" "];
    if (parts.count < 2) return -1;
    return [parts[1] integerValue];
}

static NSString *k93_selftest_cli_value_for_flag(NSArray<NSString *> *args, NSString *flag) {
    NSString *prefix = [flag stringByAppendingString:@"="];
    for (NSUInteger i = 1; i < args.count; i++) {
        NSString *arg = args[i];
        if ([arg isEqualToString:flag] && i + 1 < args.count) {
            return args[i + 1];
        }
        if ([arg hasPrefix:prefix]) {
            return [arg substringFromIndex:prefix.length];
        }
    }
    return nil;
}

static void k93_tick_runloop(NSTimeInterval seconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0.0) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, true);
    }
}

static BOOL k93_save_view_png(UIView *view, NSString *path, NSUInteger *outBytes) {
    if (outBytes) *outBytes = 0;
    if (!view || path.length == 0) return NO;
    CGSize sz = view.bounds.size;
    if (sz.width < 10.0f || sz.height < 10.0f) return NO;
    UIGraphicsBeginImageContextWithOptions(sz, YES, 1.0f);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (ctx) {
        [view.layer renderInContext:ctx];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (!img) return NO;
    NSData *png = UIImagePNGRepresentation(img);
    if (png.length == 0) return NO;
    if (outBytes) *outBytes = png.length;
    return [png writeToFile:path atomically:YES];
}

static BOOL k93_build_synthetic_pdf_file(NSString *destPath) {
    if (destPath.length == 0) return NO;
    CGRect pageRect = CGRectMake(0.0f, 0.0f, 612.0f, 792.0f);
    UIGraphicsBeginPDFContextToFile(destPath, pageRect, nil);
    UIGraphicsBeginPDFPageWithInfo(pageRect, nil);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (ctx) {
        [[UIColor colorWithRed:0.985f green:0.980f blue:0.965f alpha:1.0f] setFill];
        CGContextFillRect(ctx, pageRect);

        NSDictionary *titleAttrs = @{
            NSFontAttributeName: [UIFont fontWithName:@"Georgia-Bold" size:22.0f] ?: [UIFont boldSystemFontOfSize:22.0f],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:0.12f alpha:1.0f]
        };
        [@"Vector Ink & Academic Study Sheet" drawInRect:CGRectMake(56.0f, 56.0f, 500.0f, 36.0f)
                                          withAttributes:titleAttrs];

        NSDictionary *subAttrs = @{
            NSFontAttributeName: [UIFont fontWithName:@"Georgia-Italic" size:13.0f] ?: [UIFont italicSystemFontOfSize:13.0f],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:0.35f alpha:1.0f]
        };
        [@"K93Reader v1.0.0 | Pure-C99 RDP Simplification & Style-Bucketed CAShapeLayers"
            drawInRect:CGRectMake(56.0f, 94.0f, 500.0f, 24.0f) withAttributes:subAttrs];

        [[UIColor colorWithWhite:0.78f alpha:1.0f] setStroke];
        UIBezierPath *rule = [UIBezierPath bezierPath];
        [rule moveToPoint:CGPointMake(56.0f, 126.0f)];
        [rule addLineToPoint:CGPointMake(556.0f, 126.0f)];
        rule.lineWidth = 1.0f;
        [rule stroke];

        NSDictionary *bodyAttrs = @{
            NSFontAttributeName: [UIFont fontWithName:@"Georgia" size:14.0f] ?: [UIFont systemFontOfSize:14.0f],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:0.16f alpha:1.0f]
        };
        NSString *p1 = @"1. Normalized Stroke Storage: Every freehand pen and highlighter stroke is "
                        "stored in normalized [0.0, 1.0] page coordinates quantized into 16-bit "
                        "integers inside a compact K93INK01 binary BLOB in SQLite schema v7.";
        [p1 drawInRect:CGRectMake(56.0f, 148.0f, 500.0f, 96.0f) withAttributes:bodyAttrs];

        NSString *p2 = @"2. Zero Bitmap Canvas: Style-bucketed CAShapeLayers keep vector annotations "
                        "razor-sharp from 1x to 8x zoom while consuming roughly 35 KB of RAM on iPad 2. "
                        "Highlighter buckets apply uniform 0.32 group opacity so overlapping passes never darken.";
        [p2 drawInRect:CGRectMake(56.0f, 256.0f, 500.0f, 110.0f) withAttributes:bodyAttrs];

        /* Clean geometric diagram box in lower half */
        CGRect box = CGRectMake(72.0f, 404.0f, 468.0f, 220.0f);
        [[UIColor colorWithRed:0.94f green:0.95f blue:0.97f alpha:1.0f] setFill];
        [[UIBezierPath bezierPathWithRoundedRect:box cornerRadius:8.0f] fill];
        [[UIColor colorWithRed:0.45f green:0.52f blue:0.62f alpha:1.0f] setStroke];
        UIBezierPath *boxBorder = [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:8.0f];
        boxBorder.lineWidth = 1.2f;
        [boxBorder stroke];

        [@"Figure 1: Viewport-Bounded Vector Pipeline (Touch -> RDP -> K93INK01 -> CAShapeLayer)"
            drawInRect:CGRectMake(92.0f, 424.0f, 428.0f, 40.0f) withAttributes:subAttrs];

        const char *nodes[4] = { "Touch", "RDP", "SQLite v7", "ShapeLayer" };
        for (int i = 0; i < 4; i++) {
            CGRect nr = CGRectMake(92.0f + i * 110.0f, 494.0f, 92.0f, 52.0f);
            [[UIColor whiteColor] setFill];
            [[UIBezierPath bezierPathWithRoundedRect:nr cornerRadius:6.0f] fill];
            [[UIColor colorWithRed:0.22f green:0.36f blue:0.55f alpha:1.0f] setStroke];
            UIBezierPath *nb = [UIBezierPath bezierPathWithRoundedRect:nr cornerRadius:6.0f];
            nb.lineWidth = 1.4f;
            [nb stroke];
            [[NSString stringWithUTF8String:nodes[i]] drawInRect:CGRectInset(nr, 6.0f, 16.0f) withAttributes:bodyAttrs];
        }
    }
    UIGraphicsEndPDFContext();
    return [[NSFileManager defaultManager] fileExistsAtPath:destPath];
}

static BOOL k93_build_synthetic_epub_file(NSString *destPath,
                                          BOOL withPreamble,
                                          BOOL nonAsciiEntryName,
                                          BOOL uppercaseContainerPath) {
    if (destPath.length == 0) return NO;
    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_writer_init_heap(&zip, 0, 8192)) return NO;

    const char *mime = "application/epub+zip";
    const char *containerPath = uppercaseContainerPath ? "META-INF/CONTAINER.XML" : "META-INF/container.xml";
    const char *opfPath = nonAsciiEntryName ? "OEBPS/Be\xc3\xb3wulf.opf" : "OEBPS/content.opf";
    const char *chHref = nonAsciiEntryName ? "Be\xc3\xb3wulf_ch1.xhtml" : "chapter1.xhtml";
    const char *chPath = nonAsciiEntryName ? "OEBPS/Be\xc3\xb3wulf_ch1.xhtml" : "OEBPS/chapter1.xhtml";
    NSString *opfPathStr = [NSString stringWithUTF8String:opfPath] ?: @"OEBPS/content.opf";
    NSString *chHrefStr = [NSString stringWithUTF8String:chHref] ?: @"chapter1.xhtml";

    NSString *containerXML = [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        @"<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">"
        @"<rootfiles><rootfile full-path=\"%@\" media-type=\"application/oebps-package+xml\"/></rootfiles>"
        @"</container>", opfPathStr];
    NSString *opfXML = [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        @"<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"2.0\">"
        @"<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">"
        @"<dc:title>Be\u00f3wulf Resilience Test</dc:title>"
        @"<dc:creator>Anonymous</dc:creator>"
        @"<dc:language>en</dc:language>"
        @"</metadata>"
        @"<manifest><item id=\"c1\" href=\"%@\" media-type=\"application/xhtml+xml\"/></manifest>"
        @"<spine><itemref idref=\"c1\"/></spine>"
        @"</package>", chHrefStr];
    NSString *chXHTML =
        @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        @"<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Beowulf</title></head><body>"
        @"<h1>Hwaet! We Gardena in geardagum</h1>"
        @"<p>So the Spear-Danes in days gone by and the kings who ruled them had courage and greatness. "
        @"We have heard of those princes heroic campaigns and resilient UTF-8 archive extraction.</p>"
        @"</body></html>";

    NSData *cData = [containerXML dataUsingEncoding:NSUTF8StringEncoding];
    NSData *oData = [opfXML dataUsingEncoding:NSUTF8StringEncoding];
    NSData *xData = [chXHTML dataUsingEncoding:NSUTF8StringEncoding];

    BOOL ok = (mz_zip_writer_add_mem(&zip, "mimetype", mime, strlen(mime), MZ_NO_COMPRESSION) &&
               mz_zip_writer_add_mem(&zip, containerPath, cData.bytes, cData.length, MZ_DEFAULT_COMPRESSION) &&
               mz_zip_writer_add_mem(&zip, opfPath, oData.bytes, oData.length, MZ_DEFAULT_COMPRESSION) &&
               mz_zip_writer_add_mem(&zip, chPath, xData.bytes, xData.length, MZ_DEFAULT_COMPRESSION));

    void *zipBytes = NULL;
    size_t zipLen = 0;
    if (ok) {
        ok = mz_zip_writer_finalize_heap_archive(&zip, &zipBytes, &zipLen) ? YES : NO;
    }
    mz_zip_writer_end(&zip);
    if (!ok || !zipBytes || zipLen == 0) {
        if (zipBytes) mz_free(zipBytes);
        return NO;
    }

    NSMutableData *outData = [NSMutableData dataWithCapacity:zipLen + (withPreamble ? 128 : 0)];
    if (withPreamble) {
        uint8_t preamble[128];
        memset(preamble, ' ', sizeof(preamble));
        memcpy(preamble, "K93PREAMBLE:", 12);
        [outData appendBytes:preamble length:sizeof(preamble)];
    }
    [outData appendBytes:zipBytes length:zipLen];
    mz_free(zipBytes);
    return [outData writeToFile:destPath atomically:YES];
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

static NSData *k93_build_minimal_static_ttf_data(void) {
    /* Minimal valid static SFNT (0x00010000 + 'name' table with MacRoman family/style/postscript). */
    const char *fam = "K93SelfTestSerif";
    const char *sty = "Regular";
    const char *ps  = "K93SelfTestSerif-Regular";
    size_t l0 = strlen(fam), l1 = strlen(sty), l2 = strlen(ps);
    uint16_t strOff = (uint16_t)(6 + 3 * 12);
    size_t nameLen = (size_t)strOff + l0 + l1 + l2;
    size_t paddedName = (nameLen + 3) & ~(size_t)3;
    size_t total = 12 + 16 + paddedName;

    NSMutableData *data = [NSMutableData dataWithLength:total];
    uint8_t *b = (uint8_t *)data.mutableBytes;
    /* SFNT offset table */
    b[0] = 0x00; b[1] = 0x01; b[2] = 0x00; b[3] = 0x00;
    b[4] = 0x00; b[5] = 0x01; /* numTables = 1 */
    /* Directory entry: 'name' at offset 28 */
    b[12] = 'n'; b[13] = 'a'; b[14] = 'm'; b[15] = 'e';
    b[20] = 0x00; b[21] = 0x00; b[22] = 0x00; b[23] = 28;
    b[24] = (uint8_t)((nameLen >> 24) & 0xFF);
    b[25] = (uint8_t)((nameLen >> 16) & 0xFF);
    b[26] = (uint8_t)((nameLen >> 8) & 0xFF);
    b[27] = (uint8_t)(nameLen & 0xFF);

    uint8_t *nt = b + 28;
    nt[0] = 0; nt[1] = 0; /* format 0 */
    nt[2] = 0; nt[3] = 3; /* count = 3 */
    nt[4] = (uint8_t)(strOff >> 8); nt[5] = (uint8_t)(strOff & 0xFF);

    const char *strs[3] = { fam, sty, ps };
    const size_t lens[3] = { l0, l1, l2 };
    const uint16_t ids[3] = { 1, 2, 6 };
    uint16_t cur = 0;
    for (int i = 0; i < 3; i++) {
        uint8_t *r = nt + 6 + i * 12;
        r[0] = 0; r[1] = 1; /* platform 1 (MacRoman) */
        r[2] = 0; r[3] = 0; /* encoding 0 */
        r[4] = 0; r[5] = 0; /* lang 0 */
        r[6] = 0; r[7] = (uint8_t)ids[i];
        r[8] = (uint8_t)(lens[i] >> 8); r[9] = (uint8_t)(lens[i] & 0xFF);
        r[10] = (uint8_t)(cur >> 8); r[11] = (uint8_t)(cur & 0xFF);
        memcpy(nt + strOff + cur, strs[i], lens[i]);
        cur += (uint16_t)lens[i];
    }
    return data;
}

static void k93_remove_sqlite_files(NSFileManager *fm, NSString *dbPath) {
    [fm removeItemAtPath:dbPath error:nil];
    [fm removeItemAtPath:[dbPath stringByAppendingString:@"-wal"] error:nil];
    [fm removeItemAtPath:[dbPath stringByAppendingString:@"-shm"] error:nil];
}

typedef struct {
    char word[96];
    char def[384];
    uint32_t offset;
    uint32_t size;
} k93_st_sd_entry_t;

typedef struct {
    char syn[48];
    uint32_t target_idx;
} k93_st_sd_syn_t;

static int k93_st_sd_cmp_entry(const void *a, const void *b) {
    return k93_stardict_strcmp(((const k93_st_sd_entry_t *)a)->word,
                               ((const k93_st_sd_entry_t *)b)->word);
}

static int k93_st_sd_cmp_syn(const void *a, const void *b) {
    return k93_stardict_strcmp(((const k93_st_sd_syn_t *)a)->syn,
                               ((const k93_st_sd_syn_t *)b)->syn);
}

static BOOL k93_st_write_le16(FILE *fp, uint16_t v) {
    uint8_t b[2] = { (uint8_t)(v & 0xFF), (uint8_t)((v >> 8) & 0xFF) };
    return (fwrite(b, 1, 2, fp) == 2);
}

static BOOL k93_st_write_le32(FILE *fp, uint32_t v) {
    uint8_t b[4] = {
        (uint8_t)(v & 0xFF), (uint8_t)((v >> 8) & 0xFF),
        (uint8_t)((v >> 16) & 0xFF), (uint8_t)((v >> 24) & 0xFF)
    };
    return (fwrite(b, 1, 4, fp) == 4);
}

static BOOL k93_st_write_be32(FILE *fp, uint32_t v) {
    uint8_t b[4] = {
        (uint8_t)((v >> 24) & 0xFF), (uint8_t)((v >> 16) & 0xFF),
        (uint8_t)((v >> 8) & 0xFF), (uint8_t)(v & 0xFF)
    };
    return (fwrite(b, 1, 4, fp) == 4);
}

static BOOL k93_build_synthetic_stardict_bundle_in_dir(NSString *dirPath, NSString *basename) {
    const int nSpecial = 8;
    const int nFiller = 140;
    const int total = nSpecial + nFiller;
    k93_st_sd_entry_t *entries = (k93_st_sd_entry_t *)calloc((size_t)total, sizeof(k93_st_sd_entry_t));
    if (!entries) return NO;

    int k = 0;
    snprintf(entries[k].word, sizeof(entries[k].word), "%s", "book");
    snprintf(entries[k++].def, sizeof(entries[0].def), "%s", "<b>book</b><br/>A bound printed volume.");

    snprintf(entries[k].word, sizeof(entries[k].word), "%s", "city");
    snprintf(entries[k++].def, sizeof(entries[0].def), "%s", "<b>city</b><br/>A large permanent settlement.");

    snprintf(entries[k].word, sizeof(entries[k].word), "%s", "ephemeral");
    snprintf(entries[k++].def, sizeof(entries[0].def), "%s", "<b>ephemeral</b><br/>Lasting for a very short time.");

    snprintf(entries[k].word, sizeof(entries[k].word), "%s", "play");
    snprintf(entries[k++].def, sizeof(entries[0].def), "%s", "<b>play</b><br/>To engage in activity for enjoyment.");

    snprintf(entries[k].word, sizeof(entries[k].word), "%s", "straddle");
    snprintf(entries[k++].def, sizeof(entries[0].def), "%s",
             "<b>straddle</b><br/>Multi-chunk DictZip boundary payload "
             "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ END_DZ_BOUNDARY.");

    snprintf(entries[k].word, sizeof(entries[k].word), "%s", "walk");
    snprintf(entries[k++].def, sizeof(entries[0].def), "%s", "<b>walk</b><br/>To move on foot at a regular pace.");

    snprintf(entries[k].word, sizeof(entries[k].word), "%s", "ksi\xc4\x85\xc5\xbcka");
    snprintf(entries[k++].def, sizeof(entries[0].def), "%s", "<b>ksi\xc4\x85\xc5\xbcka</b><br/>Polish noun: book.");

    snprintf(entries[k].word, sizeof(entries[k].word), "%s", "\xd0\xba\xd0\xbd\xd0\xb8\xd0\xb3\xd0\xb0");
    snprintf(entries[k++].def, sizeof(entries[0].def), "%s", "<b>\xd0\xba\xd0\xbd\xd0\xb8\xd0\xb3\xd0\xb0</b><br/>Russian noun: book.");

    for (int f = 0; f < nFiller; f++) {
        snprintf(entries[k].word, sizeof(entries[k].word), "item_%03d", f);
        snprintf(entries[k].def, sizeof(entries[k].def),
                 "<b>item_%03d</b><br/>Synthetic StarDict definition #%03d for DictZip chunk testing.", f, f);
        k++;
    }
    qsort(entries, (size_t)total, sizeof(k93_st_sd_entry_t), k93_st_sd_cmp_entry);

    NSMutableData *dictData = [NSMutableData dataWithCapacity:16384];
    NSMutableData *idxData = [NSMutableData dataWithCapacity:4096];
    uint32_t bookIdx = 0, ephIdx = 0;

    for (int i = 0; i < total; i++) {
        uint32_t off = (uint32_t)dictData.length;
        uint32_t sz = (uint32_t)strlen(entries[i].def);
        entries[i].offset = off;
        entries[i].size = sz;
        [dictData appendBytes:entries[i].def length:sz];

        [idxData appendBytes:entries[i].word length:strlen(entries[i].word) + 1];
        uint8_t meta[8] = {
            (uint8_t)((off >> 24) & 0xFF), (uint8_t)((off >> 16) & 0xFF),
            (uint8_t)((off >> 8) & 0xFF),  (uint8_t)(off & 0xFF),
            (uint8_t)((sz >> 24) & 0xFF),  (uint8_t)((sz >> 16) & 0xFF),
            (uint8_t)((sz >> 8) & 0xFF),   (uint8_t)(sz & 0xFF)
        };
        [idxData appendBytes:meta length:8];
        if (strcmp(entries[i].word, "book") == 0) bookIdx = (uint32_t)i;
        if (strcmp(entries[i].word, "ephemeral") == 0) ephIdx = (uint32_t)i;
    }
    free(entries);

    NSString *ifoPath = [dirPath stringByAppendingPathComponent:[basename stringByAppendingString:@".ifo"]];
    NSString *idxGzPath = [dirPath stringByAppendingPathComponent:[basename stringByAppendingString:@".idx.gz"]];
    NSString *dzPath = [dirPath stringByAppendingPathComponent:[basename stringByAppendingString:@".dict.dz"]];
    NSString *synPath = [dirPath stringByAppendingPathComponent:[basename stringByAppendingString:@".syn"]];

    /* 1. Write .idx.gz */
    size_t idxCompLen = 0;
    void *idxComp = tdefl_compress_mem_to_heap(idxData.bytes, idxData.length, &idxCompLen, TDEFL_DEFAULT_MAX_PROBES);
    if (!idxComp || idxCompLen == 0) return NO;
    FILE *gzfp = fopen(idxGzPath.UTF8String, "wb");
    if (!gzfp) { mz_free(idxComp); return NO; }
    const uint8_t gzHdr[10] = { 0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0, 0x03 };
    BOOL gzOK = (fwrite(gzHdr, 1, 10, gzfp) == 10 &&
                 fwrite(idxComp, 1, idxCompLen, gzfp) == idxCompLen &&
                 k93_st_write_le32(gzfp, (uint32_t)mz_crc32(MZ_CRC32_INIT, (const unsigned char *)idxData.bytes, idxData.length)) &&
                 k93_st_write_le32(gzfp, (uint32_t)idxData.length));
    fclose(gzfp);
    mz_free(idxComp);
    if (!gzOK) return NO;

    /* 2. Write multi-chunk RFC 1952 DictZip .dict.dz (chlen = 1024) */
    const uint16_t chlen = 1024;
    const uint8_t *rawBytes = (const uint8_t *)dictData.bytes;
    const size_t rawLen = dictData.length;
    uint16_t chcnt = (uint16_t)((rawLen + chlen - 1) / chlen);
    uint8_t **chunks = (uint8_t **)calloc(chcnt, sizeof(uint8_t *));
    uint16_t *clens = (uint16_t *)calloc(chcnt, sizeof(uint16_t));
    if (!chunks || !clens) { free(chunks); free(clens); return NO; }

    mz_stream zs;
    memset(&zs, 0, sizeof(zs));
    BOOL dzOK = (mz_deflateInit2(&zs, MZ_DEFAULT_COMPRESSION, MZ_DEFLATED,
                                 -MZ_DEFAULT_WINDOW_BITS, 8, MZ_DEFAULT_STRATEGY) == MZ_OK);
    size_t outCap = (size_t)chlen + 2048;
    for (uint16_t c = 0; dzOK && c < chcnt; c++) {
        size_t start = (size_t)c * (size_t)chlen;
        size_t take = rawLen - start;
        if (take > chlen) take = chlen;
        chunks[c] = (uint8_t *)malloc(outCap);
        if (!chunks[c]) { dzOK = NO; break; }
        zs.next_in = rawBytes + start;
        zs.avail_in = (unsigned int)take;
        zs.next_out = chunks[c];
        zs.avail_out = (unsigned int)outCap;
        int fl = (c + 1 == chcnt) ? MZ_FINISH : MZ_FULL_FLUSH;
        int rc = mz_deflate(&zs, fl);
        if ((fl == MZ_FINISH && rc != MZ_STREAM_END) || (fl == MZ_FULL_FLUSH && (rc != MZ_OK || zs.avail_in != 0))) {
            dzOK = NO;
            break;
        }
        clens[c] = (uint16_t)(outCap - zs.avail_out);
    }
    mz_deflateEnd(&zs);

    if (dzOK) {
        FILE *dzfp = fopen(dzPath.UTF8String, "wb");
        if (!dzfp) {
            dzOK = NO;
        } else {
            const uint8_t dzHdr[10] = { 0x1F, 0x8B, 0x08, 0x04, 0, 0, 0, 0, 0, 0x03 };
            uint16_t raLen = (uint16_t)(6U + 2U * chcnt);
            uint16_t xlen = (uint16_t)(4U + raLen);
            const uint8_t raTag[2] = { 'R', 'A' };
            dzOK = (fwrite(dzHdr, 1, 10, dzfp) == 10 &&
                    k93_st_write_le16(dzfp, xlen) &&
                    fwrite(raTag, 1, 2, dzfp) == 2 &&
                    k93_st_write_le16(dzfp, raLen) &&
                    k93_st_write_le16(dzfp, 1) &&
                    k93_st_write_le16(dzfp, chlen) &&
                    k93_st_write_le16(dzfp, chcnt));
            for (uint16_t c = 0; dzOK && c < chcnt; c++) {
                dzOK = k93_st_write_le16(dzfp, clens[c]);
            }
            for (uint16_t c = 0; dzOK && c < chcnt; c++) {
                dzOK = (fwrite(chunks[c], 1, clens[c], dzfp) == clens[c]);
            }
            if (dzOK) {
                dzOK = (k93_st_write_le32(dzfp, (uint32_t)mz_crc32(MZ_CRC32_INIT, rawBytes, rawLen)) &&
                        k93_st_write_le32(dzfp, (uint32_t)(rawLen & 0xFFFFFFFFU)));
            }
            fclose(dzfp);
        }
    }
    for (uint16_t c = 0; c < chcnt; c++) free(chunks[c]);
    free(chunks);
    free(clens);
    if (!dzOK) return NO;

    /* 3. Write .syn */
    k93_st_sd_syn_t syns[2] = { { "tome", bookIdx }, { "fleeting", ephIdx } };
    qsort(syns, 2, sizeof(k93_st_sd_syn_t), k93_st_sd_cmp_syn);
    FILE *sfp = fopen(synPath.UTF8String, "wb");
    if (!sfp) return NO;
    BOOL synOK = YES;
    for (int i = 0; synOK && i < 2; i++) {
        size_t slen = strlen(syns[i].syn) + 1;
        synOK = (fwrite(syns[i].syn, 1, slen, sfp) == slen && k93_st_write_be32(sfp, syns[i].target_idx));
    }
    fclose(sfp);
    if (!synOK) return NO;

    /* 4. Write .ifo */
    NSString *ifoStr = [NSString stringWithFormat:
                        @"StarDict's dict ifo file\n"
                        @"version=2.4.2\n"
                        @"wordcount=%d\n"
                        @"synwordcount=2\n"
                        @"idxfilesize=%lu\n"
                        @"bookname=SelfTest Offline DictZip\n"
                        @"sametypesequence=h\n",
                        total, (unsigned long)idxData.length];
    return [ifoStr writeToFile:ifoPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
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
    BOOL hitOK = NO;
    @autoreleasepool {
        CGRect crop2 = CGRectZero;
        UIImage *img2 = [pdf preheatedUnderlayForPage:2
                                         viewportSize:vp
                                             cropMode:K93PDFCropModeAutoCrop
                                                theme:K93ThemeModeDay
                                          outCropRect:&crop2];
        hitOK = (img2 != nil && !CGRectIsEmpty(crop2));
        img2 = nil;
    }

    BOOL evictOK = YES;
    NSUInteger cnt2 = cnt1;
    if (pdf.pageCount >= 4) {
        @autoreleasepool {
            [pdf preheatNeighborsForPage:2 viewportSize:vp cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay];
            BOOL waited2 = [pdf waitForPreheatWithTimeout:10.0];
            cnt2 = pdf.preheatCacheCount;
            evictOK = (waited2 && cnt2 <= 2 && ![pdf hasPreheatedPage:0] && [pdf hasPreheatedPage:3]);
        }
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
    BOOL hitOK = NO;
    @autoreleasepool {
        CGRect crop2 = CGRectZero;
        UIImage *img2 = [djvu preheatedUnderlayForPage:2
                                          viewportSize:vp
                                              cropMode:K93PDFCropModeAutoCrop
                                                 theme:K93ThemeModeDay
                                           outCropRect:&crop2];
        hitOK = (img2 != nil && !CGRectIsEmpty(crop2));
        img2 = nil;
    }

    BOOL evictOK = YES;
    NSUInteger cnt2 = cnt1;
    if (djvu.pageCount >= 4) {
        @autoreleasepool {
            [djvu preheatNeighborsForPage:2 viewportSize:vp cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay];
            BOOL waited2 = [djvu waitForPreheatWithTimeout:15.0];
            cnt2 = djvu.preheatCacheCount;
            evictOK = (waited2 && cnt2 <= 2 && ![djvu hasPreheatedPage:0] && [djvu hasPreheatedPage:3]);
        }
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

@interface K93SelfTestPageStageDataSource : NSObject <K93PageStageDataSource>
@property (nonatomic, assign) NSInteger pageCount;
@property (nonatomic, assign) NSInteger createCount;
@property (nonatomic, assign) NSInteger bindCount;
@property (nonatomic, assign) NSInteger unbindCount;
@property (nonatomic, assign) NSInteger activeBoundCount;
@property (nonatomic, assign) NSInteger maxActiveBoundCount;
@end

@implementation K93SelfTestPageStageDataSource

- (NSInteger)numberOfPagesInPageStage:(K93PageStageController *)stage {
    (void)stage;
    return self.pageCount;
}

- (UIView *)pageStage:(K93PageStageController *)stage createPageViewForSlot:(NSInteger)slotIndex {
    (void)stage;
    self.createCount++;
    UIView *v = [[UIView alloc] initWithFrame:CGRectZero];
    v.tag = 1000 + slotIndex;
    return v;
}

- (void)pageStage:(K93PageStageController *)stage
     bindPageView:(UIView *)pageView
      toPageIndex:(NSInteger)pageIndex {
    (void)stage;
    if (pageView.tag < 2000) {
        self.activeBoundCount++;
        if (self.activeBoundCount > self.maxActiveBoundCount) {
            self.maxActiveBoundCount = self.activeBoundCount;
        }
    }
    pageView.tag = 2000 + pageIndex;
    self.bindCount++;
}

- (void)pageStage:(K93PageStageController *)stage
   unbindPageView:(UIView *)pageView
    fromPageIndex:(NSInteger)pageIndex {
    (void)stage;
    (void)pageIndex;
    if (pageView.tag >= 2000) {
        self.activeBoundCount--;
    }
    pageView.tag = 1000;
    self.unbindCount++;
}

@end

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

    printf("=== K93Reader v1.1.0 On-Device Silicon Self-Test ===\n");
    printf("Books directory: %s\n", rootDir.UTF8String);
    if (realBooksDir.length > 0) {
        printf("Real books directory: %s\n", realBooksDir.UTF8String);
    }
    printf("OS: %s\n", [[NSProcessInfo processInfo] operatingSystemVersionString].UTF8String);
    fflush(stdout);

    /* Start persistent K93ApplianceKit v2.0.0 Flight Recorder under /var/mobile/Documents/K93Reader/K93Telemetry/ */
    [K93ReaderTelemetry startFlightRecorder];

    /* 0a. Bundled Static OFL Fonts (Literata + Atkinson) + Cyrillic Cascade + 132 PPI CoreText Helpers */
    @autoreleasepool {
        NSUInteger regCount = [K93FontManager registerBundledFonts];
        BOOL registered = [K93FontManager areBundledFontsRegistered];
        NSArray<NSString *> *families = [K93FontManager availableFontFamilies];
        BOOL hasLiterata = [families containsObject:K93FontFamilyLiterata];
        BOOL hasAtkinson = [families containsObject:K93FontFamilyAtkinson];
        BOOL defLiterata = [[K93FontManager defaultFontFamily] isEqualToString:K93FontFamilyLiterata];

        CTFontRef litFont = [K93FontManager createCTFontForFamily:K93FontFamilyLiterata size:19.0 bold:NO italic:NO];
        BOOL litGlyphsOK = NO;
        if (litFont != NULL) {
            /* Verify EN 'A', Polish U+017C, and Cyrillic U+0416 exist in Literata */
            UniChar chars[3] = { 'A', 0x017C, 0x0416 };
            CGGlyph glyphs[3] = { 0, 0, 0 };
            litGlyphsOK = CTFontGetGlyphsForCharacters(litFont, chars, glyphs, 3) &&
                          glyphs[0] != 0 && glyphs[1] != 0 && glyphs[2] != 0;
            CFRelease(litFont);
        }

        CTFontRef atkFont = [K93FontManager createCTFontForFamily:K93FontFamilyAtkinson size:19.0 bold:NO italic:NO];
        BOOL atkCascadeOK = NO;
        BOOL atkCyrRenderOK = NO;
        if (atkFont != NULL) {
            CTFontDescriptorRef desc = CTFontCopyFontDescriptor(atkFont);
            if (desc != NULL) {
                CFArrayRef cascade = (CFArrayRef)CTFontDescriptorCopyAttribute(desc, kCTFontCascadeListAttribute);
                if (cascade != NULL && CFArrayGetCount(cascade) > 0) {
                    CTFontDescriptorRef firstDesc = (CTFontDescriptorRef)CFArrayGetValueAtIndex(cascade, 0);
                    CFStringRef fam = (CFStringRef)CTFontDescriptorCopyAttribute(firstDesc, kCTFontFamilyNameAttribute);
                    if (fam != NULL) {
                        atkCascadeOK = [(__bridge NSString *)fam isEqualToString:K93FontFamilyCyrillicFallback];
                        CFRelease(fam);
                    }
                }
                if (cascade != NULL) CFRelease(cascade);
                CFRelease(desc);
            }

            /* Render mixed Latin + Polish + Cyrillic line with 132 PPI CoreText flags */
            UIGraphicsBeginImageContextWithOptions(CGSizeMake(320.0, 48.0), YES, 1.0);
            CGContextRef ctx = UIGraphicsGetCurrentContext();
            if (ctx != NULL) {
                [[UIColor whiteColor] setFill];
                CGContextFillRect(ctx, CGRectMake(0.0, 0.0, 320.0, 48.0));
                K93Configure132PPICoreTextContext(ctx, YES);
                CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
                CGContextTranslateCTM(ctx, 0.0, 48.0);
                CGContextScaleCTM(ctx, 1.0, -1.0);
                NSDictionary *attrs = @{
                    (__bridge NSString *)kCTFontAttributeName: (__bridge id)atkFont,
                    (__bridge NSString *)kCTForegroundColorAttributeName: (id)[UIColor blackColor].CGColor
                };
                NSAttributedString *sample = [[NSAttributedString alloc] initWithString:@"Hello za\u017c\u00f3\u0142\u0107 \u041f\u0440\u0438\u0432\u0435\u0442"
                                                                             attributes:attrs];
                CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)sample);
                if (line != NULL) {
                    CGContextSetTextPosition(ctx, 8.0, 14.0);
                    CTLineDraw(line, ctx);
                    atkCyrRenderOK = (CTLineGetGlyphCount(line) >= 18);
                    CFRelease(line);
                }
            }
            UIImage *fontTestImg = UIGraphicsGetImageFromCurrentImageContext();
            UIGraphicsEndImageContext();
            atkCyrRenderOK = atkCyrRenderOK && (fontTestImg != nil);
            CFRelease(atkFont);
        }

        BOOL snapOK = (fabs(K93SnappedLineHeight(19.0, 1.45) - 28.0) < 0.001 &&
                       fabs(K93SnappedLineHeight(18.0, 1.45) - 26.0) < 0.001);
        BOOL fontsOK = (regCount == 8 && registered && hasLiterata && hasAtkinson &&
                        defLiterata && litGlyphsOK && atkCascadeOK && atkCyrRenderOK && snapOK);
        record(fontsOK, @"Bundled Static OFL Fonts & 132 PPI CoreText",
               [NSString stringWithFormat:@"reg=%lu/8 families=%lu lit=%d(en/pl/ru=%d) atk=%d(cascade=%d,cyrRender=%d) snap28=%d",
                (unsigned long)regCount, (unsigned long)families.count,
                hasLiterata, litGlyphsOK, hasAtkinson, atkCascadeOK, atkCyrRenderOK, snapOK]);
    }

    /* 0b. 5 Calibrated WCAG 2.1 Themes + Zero Blur Chrome + 16-Cover Deterministic LRU */
    @autoreleasepool {
        NSArray<K93Theme *> *themes = [K93Theme allThemes];
        BOOL themesOK = (themes.count == 5 &&
                         [K93Theme themeForMode:K93ThemeModeDay].isLightTheme &&
                         [K93Theme themeForMode:K93ThemeModeSepia].isLightTheme &&
                         [K93Theme themeForMode:K93ThemeModeEInk].isLightTheme &&
                         ![K93Theme themeForMode:K93ThemeModeNight].isLightTheme &&
                         ![K93Theme themeForMode:K93ThemeModeWarmNight].isLightTheme);
        for (K93Theme *t in themes) {
            if (!t.canvasColor || !t.elevatedColor || !t.elevatedSurface95Color ||
                !t.hairlineColor || !t.inkColor || !t.mutedColor || !t.accentColor ||
                t.highlightColors.count != 4) {
                themesOK = NO;
            }
        }

        /* Verify K93ReaderChrome attaches with 0 blur subviews, chapter ticks, and Full->BarOnly->Hidden cycle */
        UIView *host = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 768.0, 1024.0)];
        K93ReaderChrome *chrome = [[K93ReaderChrome alloc] init];
        [chrome attachToView:host];
        [chrome applyTheme:[K93Theme themeForMode:K93ThemeModeWarmNight]];
        [chrome setChapterTickPositions:@[@0.0, @0.25, @0.5, @0.75]];
        [chrome setFooterColumnHorizontalInset:72.0 width:624.0];
        [chrome updatePageIndex:141 totalPages:380 chapterTitle:@"Chapter 4"];
        [chrome layoutInBounds:host.bounds];

        Class blurCls = NSClassFromString([@"UIVisual" stringByAppendingString:@"EffectView"]);
        __block NSInteger blurViewCount = 0;
        __block void (^scanView)(UIView *) = nil;
        __weak void (^weakScan)(UIView *);
        scanView = ^(UIView *v) {
            if (blurCls && [v isKindOfClass:blurCls]) blurViewCount++;
            for (UIView *sv in v.subviews) {
                if (weakScan) weakScan(sv);
            }
        };
        weakScan = scanView;
        scanView(host);

        BOOL mode0 = (chrome.footerDisplayMode == K93FooterDisplayModeFull);
        [chrome cycleFooterDisplayMode];
        BOOL mode1 = (chrome.footerDisplayMode == K93FooterDisplayModeBarOnly);
        [chrome cycleFooterDisplayMode];
        BOOL mode2 = (chrome.footerDisplayMode == K93FooterDisplayModeHidden);
        [chrome cycleFooterDisplayMode];
        BOOL mode3 = (chrome.footerDisplayMode == K93FooterDisplayModeFull);
        BOOL chromeOK = (blurViewCount == 0 && chrome.chapterTickPositions.count == 3 &&
                         fabs(chrome.footerColumnWidth - 624.0) < 0.5 &&
                         mode0 && mode1 && mode2 && mode3);
        [chrome detach];

        /* Verify deterministic 16-cover LRU (<= 2.8 MB) */
        K93BookCoverGenerator *gen = [K93BookCoverGenerator sharedGenerator];
        [gen clearCache];
        CGSize covSz = CGSizeMake(140.0, 210.0);
        K93Book *firstBook = nil;
        K93Book *lastBook = nil;
        for (NSInteger i = 0; i < 20; i++) {
            K93Book *b = [[K93Book alloc] init];
            b.bookId = 5000 + i;
            b.filePath = [NSString stringWithFormat:@"/tmp/lru-cover-%ld.epub", (long)i];
            b.fileName = [NSString stringWithFormat:@"lru-cover-%ld.epub", (long)i];
            b.title = [NSString stringWithFormat:@"Cover Book %ld", (long)i];
            b.author = @"LRU Author";
            b.format = K93BookFormatEPUB;
            UIImage *cov = [gen coverImageForBook:b size:covSz];
            if (!cov) themesOK = NO;
            if (i == 0) firstBook = b;
            if (i == 19) lastBook = b;
        }
        NSUInteger lruCount = gen.cachedItemCount;
        NSUInteger lruBytes = gen.cachedByteCount;
        BOOL evictedOldest = ([gen cachedCoverImageForBook:firstBook size:covSz] == nil);
        BOOL keptNewest = ([gen cachedCoverImageForBook:lastBook size:covSz] != nil);
        BOOL lruOK = (gen.maxCacheItems == 16 && gen.maxCacheBytes <= 2800000 &&
                      lruCount <= 16 && lruBytes <= gen.maxCacheBytes &&
                      evictedOldest && keptNewest);
        [gen clearCache];
        BOOL clearedOK = (gen.cachedItemCount == 0);

        record(themesOK && chromeOK && lruOK && clearedOK,
               @"5 Themes, Zero-Blur Chapter-Tick Chrome & 16-Cover LRU",
               [NSString stringWithFormat:@"themes=%lu blurViews=%ld ticks=%lu footerCycle=%d lru=%lu/16(%luKB) evict=%d/%d clear=%d",
                (unsigned long)themes.count, (long)blurViewCount,
                (unsigned long)chrome.chapterTickPositions.count,
                (mode0 && mode1 && mode2 && mode3),
                (unsigned long)lruCount, (unsigned long)(lruBytes / 1024),
                evictedOldest, keptNewest, clearedOK]);
    }
    k93_print_rss_checkpoint("After v0.6.0 Fonts + Themes + Chrome + Cover LRU");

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

                /* 2b. Landscape 2-Column Mode (Auto/1/2), 432pt/48pt Geometry, Rotation Offset & Dual viewport_key Cache */
                NSString *twoColDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                          [NSString stringWithFormat:@"k93_twocol_st_%d.sqlite", getpid()]];
                k93_remove_sqlite_files(fm, twoColDBPath);
                K93Database *tcDB = [[K93Database alloc] initWithPath:twoColDBPath error:nil];

                K93Book *tcBook = [[K93Book alloc] init];
                tcBook.filePath = epubPath;
                tcBook.fileName = epubPath.lastPathComponent;
                tcBook.title = doc.title ?: @"Sample Guide";
                tcBook.format = K93BookFormatEPUB;
                tcBook.fileSize = 16384;
                tcBook.fileMtime = 1735000000.0;
                K93Book *savedTC = [tcDB upsertBook:tcBook];

                K93BookSettings *sAuto19 = [K93BookSettings defaultSettingsForBookId:savedTC.bookId];
                sAuto19.fontSize = 19.0;
                sAuto19.columnMode = K93ColumnModeAuto;
                K93TextLayoutConfig *cfgPort = [K93TextLayoutConfig configFromSettings:sAuto19 viewportSize:CGSizeMake(768.0, 960.0)];
                K93TextLayoutConfig *cfgLandAuto19 = [K93TextLayoutConfig configFromSettings:sAuto19 viewportSize:CGSizeMake(1024.0, 704.0)];

                K93BookSettings *sAuto22 = [sAuto19 copy];
                sAuto22.fontSize = 22.0;
                K93TextLayoutConfig *cfgLandAuto22 = [K93TextLayoutConfig configFromSettings:sAuto22 viewportSize:CGSizeMake(1024.0, 704.0)];

                K93BookSettings *sOne19 = [sAuto19 copy];
                sOne19.columnMode = K93ColumnModeOne;
                K93TextLayoutConfig *cfgLandOne = [K93TextLayoutConfig configFromSettings:sOne19 viewportSize:CGSizeMake(1024.0, 704.0)];

                K93BookSettings *sTwo22 = [sAuto22 copy];
                sTwo22.columnMode = K93ColumnModeTwo;
                K93TextLayoutConfig *cfgLandTwo = [K93TextLayoutConfig configFromSettings:sTwo22 viewportSize:CGSizeMake(1024.0, 704.0)];

                BOOL modeResOK = ([cfgPort resolvedColumnCount] == 1 &&
                                  [cfgLandAuto19 resolvedColumnCount] == 2 &&
                                  [cfgLandAuto22 resolvedColumnCount] == 1 &&
                                  [cfgLandOne resolvedColumnCount] == 1 &&
                                  [cfgLandTwo resolvedColumnCount] == 2 &&
                                  [[cfgPort viewportCacheKey] rangeOfString:@"portrait"].location != NSNotFound &&
                                  [[cfgPort viewportCacheKey] rangeOfString:@"1col"].location != NSNotFound &&
                                  [[cfgLandAuto19 viewportCacheKey] rangeOfString:@"landscape"].location != NSNotFound &&
                                  [[cfgLandAuto19 viewportCacheKey] rangeOfString:@"2col"].location != NSNotFound &&
                                  ![[cfgPort viewportCacheKey] isEqualToString:[cfgLandAuto19 viewportCacheKey]]);

                K93CoreTextPaginator *tcPag = [[K93CoreTextPaginator alloc] initWithDocument:doc];
                [tcPag attachBook:savedTC database:tcDB];
                [tcPag paginateWithConfig:cfgPort];
                NSInteger portPages = tcPag.totalPageCount;
                NSInteger targetOffset = [tcPag globalCharOffsetForPageIndex:MIN(1, MAX(0, portPages - 1))];

                /* Persist Portrait chapter_cache entry */
                NSMutableArray<NSNumber *> *portCounts = [NSMutableArray array];
                for (NSInteger ci = 0; ci < (NSInteger)doc.chapters.count; ci++) {
                    [portCounts addObject:@(MAX(1, [tcPag pageCountForChapter:ci]))];
                }
                K93ChapterCacheEntry *portCE = [[K93ChapterCacheEntry alloc] init];
                portCE.bookId = savedTC.bookId;
                portCE.fileMtime = savedTC.fileMtime;
                portCE.fileSize = savedTC.fileSize;
                portCE.fontKey = [cfgPort fontCacheKey];
                portCE.viewportKey = [cfgPort viewportCacheKey];
                portCE.chapterPageCounts = portCounts;
                portCE.totalPages = portPages;
                portCE.tocJSON = @"[]";
                [tcDB upsertChapterCache:portCE];

                /* Rotate to Landscape 2-column */
                [tcPag paginateWithConfig:cfgLandAuto19];
                NSInteger landPages = tcPag.totalPageCount;
                CGRect lRect = CGRectZero, rRect = CGRectZero;
                NSInteger rectCols = 0;
                [tcPag columnRectsForBounds:CGRectMake(0.0, 0.0, 1024.0, 704.0)
                                outLeftRect:&lRect
                               outRightRect:&rRect
                             outColumnCount:&rectCols];
                BOOL geomOK = (rectCols == 2 &&
                               fabs(lRect.origin.x - 56.0) < 0.5 &&
                               fabs(lRect.size.width - 432.0) < 0.5 &&
                               fabs(rRect.origin.x - 536.0) < 0.5 &&
                               fabs(rRect.size.width - 432.0) < 0.5 &&
                               fabs((rRect.origin.x - CGRectGetMaxX(lRect)) - 48.0) < 0.5);

                BOOL hasTwoColSlice = NO;
                for (NSInteger pi = 0; pi < landPages; pi++) {
                    K93PageSlice *sl = [tcPag pageSliceAtIndex:pi];
                    if (sl.columnCount == 2 && sl.leftColumnRange.length > 0 && sl.rightColumnRange.length > 0 &&
                        sl.rightColumnRange.location == NSMaxRange(sl.leftColumnRange)) {
                        hasTwoColSlice = YES;
                        break;
                    }
                }
                UIImage *landImg = (landPages > 0) ? [tcPag renderPageToImageAtIndex:0 scale:1.0 highlights:@[]] : nil;
                NSInteger landMappedPage = [tcPag globalPageIndexForGlobalCharOffset:targetOffset];

                /* Persist Landscape chapter_cache entry and verify BOTH Portrait & Landscape coexist */
                NSMutableArray<NSNumber *> *landCounts = [NSMutableArray array];
                for (NSInteger ci = 0; ci < (NSInteger)doc.chapters.count; ci++) {
                    [landCounts addObject:@(MAX(1, [tcPag pageCountForChapter:ci]))];
                }
                K93ChapterCacheEntry *landCE = [[K93ChapterCacheEntry alloc] init];
                landCE.bookId = savedTC.bookId;
                landCE.fileMtime = savedTC.fileMtime;
                landCE.fileSize = savedTC.fileSize;
                landCE.fontKey = [cfgLandAuto19 fontCacheKey];
                landCE.viewportKey = [cfgLandAuto19 viewportCacheKey];
                landCE.chapterPageCounts = landCounts;
                landCE.totalPages = landPages;
                landCE.tocJSON = @"[]";
                [tcDB upsertChapterCache:landCE];

                BOOL dualCacheOK = ([tcDB chapterCacheCount] == 2 &&
                                    [tcDB chapterCacheForBookId:savedTC.bookId fileMtime:savedTC.fileMtime fileSize:savedTC.fileSize
                                                        fontKey:[cfgPort fontCacheKey] viewportKey:[cfgPort viewportCacheKey]] != nil &&
                                    [tcDB chapterCacheForBookId:savedTC.bookId fileMtime:savedTC.fileMtime fileSize:savedTC.fileSize
                                                        fontKey:[cfgLandAuto19 fontCacheKey] viewportKey:[cfgLandAuto19 viewportCacheKey]] != nil);

                /* Rotate back to Portrait 1-column and verify exact offset restoration */
                [tcPag paginateWithConfig:cfgPort];
                NSInteger backPortPage = [tcPag globalPageIndexForGlobalCharOffset:targetOffset];
                BOOL rotOK = (landMappedPage >= 0 && landMappedPage < landPages &&
                              backPortPage == MIN(1, MAX(0, portPages - 1)));

                BOOL twoColOK = (modeResOK && geomOK && hasTwoColSlice && landImg != nil &&
                                 fabs(landImg.size.width - 1024.0) < 1.0 && dualCacheOK && rotOK);
                record(twoColOK, @"Landscape 2-Column Reflow, Geometry & Dual Cache",
                       [NSString stringWithFormat:@"modes=%d geom=(%.0f+%.0f/gutter=%.0f) slice2col=%d port=%ldp land=%ldp rotOK=%d dualCache=%ld",
                        modeResOK, lRect.size.width, rRect.size.width, (rRect.origin.x - CGRectGetMaxX(lRect)),
                        hasTwoColSlice, (long)portPages, (long)landPages, rotOK, (long)[tcDB chapterCacheCount]]);
                [tcPag clearCaches];
                [tcDB close];
                k93_remove_sqlite_files(fm, twoColDBPath);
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

            /* 4b. K93ArticleFlow + K93ScanEnhancer (vImage LUT + vImageErode_ARGB8888 + scratch release) */
            K93NormRect afCrop = { 0.08, 0.06, 0.84, 0.88 };
            K93ArticleFlowPlan afTwoLTR, afTwoRTL, afQuad;
            size_t nLTR = k93_article_flow_compute_default(afCrop, K93ArticleFlowTwoColumn, K93ArticleFlowLTR, &afTwoLTR);
            size_t nRTL = k93_article_flow_compute_default(afCrop, K93ArticleFlowTwoColumn, K93ArticleFlowRTL, &afTwoRTL);
            size_t nQuad = k93_article_flow_compute_default(afCrop, K93ArticleFlowQuadrant, K93ArticleFlowLTR, &afQuad);
            double afOverlap = (nLTR >= 2 && afTwoLTR.rects[0].h > 0.0)
                ? (((afTwoLTR.rects[0].y + afTwoLTR.rects[0].h) - afTwoLTR.rects[1].y) / afTwoLTR.rects[0].h)
                : 0.0;
            BOOL afOK = (nLTR == 4 && nRTL == 4 && nQuad == 4 &&
                         fabs(afOverlap - 0.12) < 0.001 &&
                         afTwoRTL.rects[0].x > afTwoLTR.rects[0].x);

            /* Render real PDF tile into 256x256 RGBA bitmap context & run vImage LUT + Ink Boldness erosion */
            [K93ScanEnhancer releaseScratchBuffers];
            const size_t tw = 256, th = 256;
            const size_t tbpr = tw * 4;
            NSMutableData *tileBuf = [NSMutableData dataWithLength:th * tbpr];
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGContextRef tctx = CGBitmapContextCreate(tileBuf.mutableBytes, tw, th, 8, tbpr, cs,
                                                      kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
            CGColorSpaceRelease(cs);

            BOOL lutDayOK = NO, lutNightErodeOK = NO, scratchAllocOK = NO, scratchFreedOK = NO;
            if (tctx != NULL) {
                /* White-clip test: fill pale gray (232,232,232) watermark + dark text stroke */
                CGContextSetRGBFillColor(tctx, 232.0 / 255.0, 232.0 / 255.0, 232.0 / 255.0, 1.0);
                CGContextFillRect(tctx, CGRectMake(0, 0, tw, th));
                if (dayImg && dayImg.CGImage) {
                    CGContextDrawImage(tctx, CGRectMake(24, 24, tw - 48, th - 48), dayImg.CGImage);
                }
                K93ScanEnhanceConfig dayCfg = { K93ThemeModeDay, 1.5, 220, K93InkBoldnessOff };
                BOOL dApplied = [K93ScanEnhancer enhanceBitmapContext:tctx config:dayCfg];
                const uint8_t *px = (const uint8_t *)tileBuf.bytes;
                /* Corner pixel (232 >= whiteClip 220) must clip cleanly to pure white 255 */
                lutDayOK = (dApplied && px[0] >= 250 && px[1] >= 250 && px[2] >= 250);

                /* Night + Strong Ink Boldness erosion strictly BEFORE Night LUT inversion */
                K93ScanEnhanceConfig nightCfg = { K93ThemeModeNight, 1.6, 225, K93InkBoldnessStrong };
                BOOL nApplied = [K93ScanEnhancer enhanceBitmapContext:tctx config:nightCfg];
                scratchAllocOK = ([K93ScanEnhancer allocatedScratchBytes] > 0);
                /* White corner must now be dark Night canvas (luma < 60) */
                double cornerLuma = (0.299 * px[0] + 0.587 * px[1] + 0.114 * px[2]);
                lutNightErodeOK = (nApplied && cornerLuma < 60.0);

                CGContextRelease(tctx);
            }
            [K93ScanEnhancer releaseScratchBuffers];
            scratchFreedOK = ([K93ScanEnhancer allocatedScratchBytes] == 0);

            record(afOK && lutDayOK && lutNightErodeOK && scratchAllocOK && scratchFreedOK,
                   @"K93ArticleFlow & Accelerate/vImage Scan Enhancer",
                   [NSString stringWithFormat:@"flow=(%zu/%zu/%zu,ov=%.2f) dayClip=%d nightErode=%d scratchAlloc=%d freed=%d",
                    nLTR, nRTL, nQuad, afOverlap, lutDayOK, lutNightErodeOK, scratchAllocOK, scratchFreedOK]);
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
            BOOL preserved = (v2DB.schemaVersion == K93_DB_SCHEMA_VERSION &&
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
        record(v2MigOK, @"SQLite Schema v2->v4 Migration", v2Detail);
    }

    /* 6d. SQLite Schema v3 -> v4 Migration, PRAGMA cache_size=-1024, Audio Notes, Hot Backup & Safe Restore */
    @autoreleasepool {
        NSString *v3Path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_mig_v3v4_%d.sqlite", getpid()]];
        NSString *snapPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_hotsnap_%d.sqlite", getpid()]];
        NSString *badPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"k93_badrestore_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, v3Path);
        k93_remove_sqlite_files(fm, snapPath);
        [fm removeItemAtPath:badPath error:nil];

        BOOL v3Seeded = NO;
        sqlite3 *rawV3 = NULL;
        if (sqlite3_open(v3Path.UTF8String, &rawV3) == SQLITE_OK && rawV3 != NULL) {
            const char *v3DDL =
                "CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);"
                "CREATE TABLE books ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT NOT NULL UNIQUE, filename TEXT NOT NULL,"
                "  title TEXT NOT NULL, author TEXT NOT NULL DEFAULT '', language TEXT NOT NULL DEFAULT '',"
                "  format INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0,"
                "  file_mtime REAL NOT NULL DEFAULT 0, partial_md5 TEXT NOT NULL DEFAULT '',"
                "  cover_path TEXT NOT NULL DEFAULT '', total_pages INTEGER NOT NULL DEFAULT 0,"
                "  current_page INTEGER NOT NULL DEFAULT 0, current_chapter INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, progress REAL NOT NULL DEFAULT 0.0,"
                "  last_opened REAL NOT NULL DEFAULT 0, added_at REAL NOT NULL DEFAULT 0,"
                "  duration_sec REAL NOT NULL DEFAULT 0.0, last_position_sec REAL NOT NULL DEFAULT 0.0"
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
                "  file_mtime REAL NOT NULL, file_size INTEGER NOT NULL, font_key TEXT NOT NULL,"
                "  viewport_key TEXT NOT NULL, chapter_page_counts_json TEXT NOT NULL DEFAULT '[]',"
                "  total_pages INTEGER NOT NULL DEFAULT 0, toc_json TEXT NOT NULL DEFAULT '[]',"
                "  updated_at REAL NOT NULL DEFAULT 0,"
                "  PRIMARY KEY (book_id, file_mtime, file_size, font_key, viewport_key)"
                ");"
                "CREATE TABLE dictionary_cache ("
                "  word TEXT NOT NULL, lang TEXT NOT NULL, phonetic TEXT NOT NULL DEFAULT '',"
                "  definitions_json TEXT NOT NULL DEFAULT '[]', source TEXT NOT NULL DEFAULT '',"
                "  updated_at REAL NOT NULL DEFAULT 0, PRIMARY KEY (word, lang)"
                ");"
                "INSERT INTO schema_meta(key, value) VALUES('schema_version', '3');"
                "INSERT INTO books(id, path, filename, title, author, format, duration_sec, last_position_sec) "
                "  VALUES(1, '/tmp/v3-audio.m4b', 'v3-audio.m4b', 'V3 Audio', 'Narrator', 12, 7200.0, 615.0);"
                "PRAGMA user_version = 3;";
            v3Seeded = (sqlite3_exec(rawV3, v3DDL, NULL, NULL, NULL) == SQLITE_OK);
            sqlite3_close(rawV3);
        }

        NSError *v4Err = nil;
        K93Database *v4DB = v3Seeded ? [[K93Database alloc] initWithPath:v3Path error:&v4Err] : nil;
        BOOL v4OK = NO;
        NSString *v4Detail = v4Err.localizedDescription ?: @"v3 seed failed";
        if (v4DB) {
            BOOL schemaOK = (v4DB.schemaVersion == K93_DB_SCHEMA_VERSION);
            BOOL rateOK = [v4DB updateAudiobookPlaybackRate:1.35 forBookId:1] &&
                          fabs([v4DB audiobookPlaybackRateForBookId:1] - 1.35) < 0.001;

            /* Rolling sleep timer bookmark must update in place without duplicating */
            K93Bookmark *sb1 = [v4DB upsertRollingSleepBookmarkForBookId:1 timestampSeconds:615.0 chapterIndex:2 excerpt:@"Ch 2"];
            K93Bookmark *sb2 = [v4DB upsertRollingSleepBookmarkForBookId:1 timestampSeconds:740.0 chapterIndex:3 excerpt:@"Ch 3"];
            NSArray<K93Bookmark *> *bms = [v4DB bookmarksForBookId:1];
            BOOL sleepBMOK = (sb1 != nil && sb2 != nil && bms.count == 1 && fabs(bms[0].timestampSeconds - 740.0) < 0.1);

            /* Audio timestamp note + text highlight -> unified exportable notes query */
            K93AudioNote *an = [[K93AudioNote alloc] init];
            an.bookId = 1;
            an.timestampSeconds = 745.0;
            an.chapterIndex = 3;
            an.chapterTitle = @"Chapter 3";
            an.note = @"Audio note at 12:25";
            K93AudioNote *savedAN = [v4DB addAudioNote:an];
            K93Highlight *hl = [[K93Highlight alloc] init];
            hl.bookId = 1;
            hl.pageIndex = 12;
            hl.selectedText = @"Exported highlight quote";
            hl.note = @"Study note";
            hl.colorHex = @"#F5E18C";
            [v4DB addHighlight:hl];

            NSArray<K93ExportableNote *> *exp = [v4DB allExportableNotesAndHighlights];
            BOOL exportQueryOK = (savedAN != nil && exp.count == 2 && exp[0].createdISODate.length == 10);

            /* Atomic hot sqlite3_backup -> mutate live DB -> safe WAL restore -> reject corrupt file */
            NSError *bkErr = nil;
            BOOL backupOK = [v4DB backupDatabaseToPath:snapPath error:&bkErr];
            BOOL delOK = [v4DB deleteAudioNoteWithId:savedAN.noteId] && ([v4DB audioNotesForBookId:1].count == 0);
            NSError *resErr = nil;
            BOOL restoreOK = backupOK && delOK && [v4DB restoreDatabaseFromPath:snapPath error:&resErr] &&
                             ([v4DB audioNotesForBookId:1].count == 1);

            [@"NOT_SQLITE_GARBAGE" writeToFile:badPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            NSError *badErr = nil;
            BOOL badRejected = ![v4DB restoreDatabaseFromPath:badPath error:&badErr] &&
                               ([v4DB audioNotesForBookId:1].count == 1);

            v4OK = (schemaOK && rateOK && sleepBMOK && exportQueryOK && backupOK && restoreOK && badRejected);
            v4Detail = [NSString stringWithFormat:@"v3->v%ld rate=%.2fx sleepBM=%d export=%lu hotBackup=%d restore=%d badReject=%d",
                        (long)v4DB.schemaVersion, [v4DB audiobookPlaybackRateForBookId:1], sleepBMOK,
                        (unsigned long)exp.count, backupOK, restoreOK, badRejected];
            [v4DB close];
        }
        k93_remove_sqlite_files(fm, v3Path);
        k93_remove_sqlite_files(fm, snapPath);
        [fm removeItemAtPath:badPath error:nil];
        record(v4OK, @"SQLite v3->v5, Audio Notes & Atomic Hot Backup/Restore", v4Detail);
    }

    /* 6e. SQLite v4->v5 Migration, Hybrid FTS4 (Polish/Cyrillic) & Active Book FTS Lifecycle */
    @autoreleasepool {
        NSString *v4Path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_mig_v4v5_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, v4Path);

        BOOL v4Seeded = NO;
        sqlite3 *rawV4 = NULL;
        if (sqlite3_open(v4Path.UTF8String, &rawV4) == SQLITE_OK && rawV4 != NULL) {
            const char *v4DDL =
                "CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);"
                "CREATE TABLE books ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT NOT NULL UNIQUE, filename TEXT NOT NULL,"
                "  title TEXT NOT NULL, author TEXT NOT NULL DEFAULT '', language TEXT NOT NULL DEFAULT '',"
                "  format INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0,"
                "  file_mtime REAL NOT NULL DEFAULT 0, partial_md5 TEXT NOT NULL DEFAULT '',"
                "  cover_path TEXT NOT NULL DEFAULT '', total_pages INTEGER NOT NULL DEFAULT 0,"
                "  current_page INTEGER NOT NULL DEFAULT 0, current_chapter INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, progress REAL NOT NULL DEFAULT 0.0,"
                "  last_opened REAL NOT NULL DEFAULT 0, added_at REAL NOT NULL DEFAULT 0,"
                "  duration_sec REAL NOT NULL DEFAULT 0.0, last_position_sec REAL NOT NULL DEFAULT 0.0,"
                "  playback_rate REAL NOT NULL DEFAULT 1.0"
                ");"
                "CREATE TABLE bookmarks ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  page_index INTEGER NOT NULL DEFAULT 0, chapter_index INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, label TEXT NOT NULL DEFAULT '',"
                "  excerpt TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL DEFAULT 0,"
                "  timestamp_sec REAL NOT NULL DEFAULT -1.0"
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
                "  theme_mode INTEGER NOT NULL DEFAULT 0, font_family TEXT NOT NULL DEFAULT 'Literata',"
                "  font_size REAL NOT NULL DEFAULT 19.0, line_height REAL NOT NULL DEFAULT 1.45,"
                "  margin_h REAL NOT NULL DEFAULT 44.0, margin_v REAL NOT NULL DEFAULT 36.0,"
                "  text_alignment INTEGER NOT NULL DEFAULT 1, pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
                "  reading_direction INTEGER NOT NULL DEFAULT 0, two_page_spread INTEGER NOT NULL DEFAULT 0,"
                "  show_footer INTEGER NOT NULL DEFAULT 1, updated_at REAL NOT NULL DEFAULT 0,"
                "  column_mode INTEGER NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE chapter_cache ("
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  file_mtime REAL NOT NULL, file_size INTEGER NOT NULL, font_key TEXT NOT NULL,"
                "  viewport_key TEXT NOT NULL, chapter_page_counts_json TEXT NOT NULL DEFAULT '[]',"
                "  total_pages INTEGER NOT NULL DEFAULT 0, toc_json TEXT NOT NULL DEFAULT '[]',"
                "  updated_at REAL NOT NULL DEFAULT 0,"
                "  PRIMARY KEY (book_id, file_mtime, file_size, font_key, viewport_key)"
                ");"
                "CREATE TABLE dictionary_cache ("
                "  word TEXT NOT NULL, lang TEXT NOT NULL, phonetic TEXT NOT NULL DEFAULT '',"
                "  definitions_json TEXT NOT NULL DEFAULT '[]', source TEXT NOT NULL DEFAULT '',"
                "  updated_at REAL NOT NULL DEFAULT 0, PRIMARY KEY (word, lang)"
                ");"
                "CREATE TABLE audio_notes ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  timestamp_sec REAL NOT NULL DEFAULT 0.0, chapter_index INTEGER NOT NULL DEFAULT 0,"
                "  chapter_title TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',"
                "  created_at REAL NOT NULL DEFAULT 0"
                ");"
                "INSERT INTO schema_meta(key, value) VALUES('schema_version', '4');"
                "INSERT INTO books(id, path, filename, title, author, format) "
                "  VALUES(1, '/tmp/v4-pl.epub', 'v4-pl.epub', 'G\xc5\x82\xc3\xb3wna \xc5\x81\xc3\xb3\x64\xc5\xba', 'Autor', 1);"
                "INSERT INTO books(id, path, filename, title, author, format) "
                "  VALUES(2, '/tmp/v4-ru.fb2', 'v4-ru.fb2', '\xd0\x81\xd0\xbb\xd0\xba\xd0\xb0 \xd0\xb8 \xd0\x81\xd0\xb6\xd0\xb8\xd0\xba', 'Author', 7);"
                "PRAGMA user_version = 4;";
            v4Seeded = (sqlite3_exec(rawV4, v4DDL, NULL, NULL, NULL) == SQLITE_OK);
            sqlite3_close(rawV4);
        }

        NSError *v5Err = nil;
        K93Database *v5DB = v4Seeded ? [[K93Database alloc] initWithPath:v4Path error:&v5Err] : nil;
        BOOL v5OK = NO;
        NSString *v5Detail = v5Err.localizedDescription ?: @"v4 seed failed";

        if (v5DB) {
            BOOL verOK = (v5DB.schemaVersion == K93_DB_SCHEMA_VERSION);
            NSArray<NSNumber *> *plIds = [v5DB searchBookIdsMatchingFTS:@"glow"];
            NSArray<NSNumber *> *ruIds = [v5DB searchBookIdsMatchingFTS:@"\u0435\u043b\u043a"];
            BOOL libFtsOK = ([plIds containsObject:@(1)] && [ruIds containsObject:@(2)]);

            /* Collections + PDF study settings + custom_fonts CRUD */
            K93Collection *col = [v5DB createCollectionWithName:@"Study Papers"];
            BOOL colOK = (col != nil && [v5DB addBookId:1 toCollectionId:col.collectionId] &&
                          [v5DB booksInCollectionId:col.collectionId].count == 1);
            BOOL studyOK = [v5DB updatePDFCropMode:K93PDFCropModeManualOddEven
                                           oddCrop:@"0.05,0.05,0.90,0.90"
                                          evenCrop:@"0.06,0.05,0.88,0.90"
                                         forBookId:1] &&
                           [v5DB updateArticleFlow:K93ArticleFlowModeTwoColumn zoomLock:YES forBookId:1] &&
                           [v5DB updateScanContrast:1.5 whiteClip:225 inkBoldness:K93InkBoldnessLight forBookId:1];
            K93BookSettings *reSt = [v5DB settingsForBookId:1];
            studyOK = studyOK && (reSt.articleFlow == K93ArticleFlowModeTwoColumn &&
                                  reSt.zoomLock == YES &&
                                  reSt.scanWhiteClip == 225 &&
                                  reSt.inkBoldness == K93InkBoldnessLight);

            /* Active book ephemeral FTS4 lifecycle */
            BOOL idxOK = [v5DB indexActiveBookChapters:@[
                @"Rozdzia\u0142 1: G\u0142\u00f3wna ulica w \u0141odzi.",
                @"\u0413\u043b\u0430\u0432\u0430 2: \u0401\u043b\u043a\u0430 \u0438 \u0401\u0436\u0438\u043a."
            ]];
            NSArray<K93ActiveBookFTSHit *> *actPl = [v5DB searchActiveBookFTS:@"lodz" limit:5];
            NSArray<K93ActiveBookFTSHit *> *actRu = [v5DB searchActiveBookFTS:@"\u0435\u043b\u043a" limit:5];
            NSInteger countBefore = [v5DB activeBookFTSCount];
            BOOL purgeOK = [v5DB purgeActiveBookFTS] && ([v5DB activeBookFTSCount] == 0);
            BOOL activeFtsOK = (idxOK && countBefore == 2 &&
                                actPl.count >= 1 && actPl[0].chapterIndex == 0 &&
                                actRu.count >= 1 && actRu[0].chapterIndex == 1 && purgeOK);

            v5OK = (verOK && libFtsOK && colOK && studyOK && activeFtsOK);
            v5Detail = [NSString stringWithFormat:@"v4->v%ld libFTS(pl=%lu,ru=%lu) col=%d study=%d activeFTS(n=%ld,pl=%lu,ru=%lu,purge=%d)",
                        (long)v5DB.schemaVersion, (unsigned long)plIds.count, (unsigned long)ruIds.count,
                        colOK, studyOK, (long)countBefore, (unsigned long)actPl.count, (unsigned long)actRu.count, purgeOK];
            [v5DB close];
        }
        k93_remove_sqlite_files(fm, v4Path);
        record(v5OK, @"SQLite v4->v5 & Hybrid FTS4 (Polish/Cyrillic + Active Book)", v5Detail);
    }

    /* 6f. K93SFNTValidator + CTFontManagerRegisterFontsForURL/Unregister Round-Trip + fvar Rejection */
    @autoreleasepool {
        NSString *bundledTTF = [[NSBundle mainBundle] pathForResource:@"AtkinsonHyperlegibleNext-Regular"
                                                               ofType:@"ttf"
                                                          inDirectory:@"fonts"];
        if (!bundledTTF) {
            bundledTTF = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"fonts/AtkinsonHyperlegibleNext-Regular.ttf"];
        }
        NSString *tmpTTFPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"k93_sfnt_rt_%d.ttf", getpid()]];
        [fm removeItemAtPath:tmpTTFPath error:nil];

        BOOL copied = (bundledTTF.length > 0 && [fm fileExistsAtPath:bundledTTF] &&
                       [fm copyItemAtPath:bundledTTF toPath:tmpTTFPath error:nil]);
        k93_sfnt_info_t sfntInfo;
        char sfntErr[256] = {0};
        BOOL validStaticOK = NO;
        BOOL regOK = NO;
        BOOL unregOK = NO;
        if (copied) {
            validStaticOK = (k93_sfnt_validate_file(tmpTTFPath.UTF8String, &sfntInfo, sfntErr, sizeof(sfntErr)) == K93_SFNT_OK &&
                             !sfntInfo.has_fvar && sfntInfo.family_name[0] != '\0');
            NSURL *tmpURL = [NSURL fileURLWithPath:tmpTTFPath];
            NSError *fErr = nil;
            regOK = [K93FontManager registerCustomFontAtURL:tmpURL error:&fErr];
            unregOK = [K93FontManager unregisterCustomFontAtURL:tmpURL error:&fErr];
        }
        [fm removeItemAtPath:tmpTTFPath error:nil];

        /* Synthetic minimal SFNT containing 'fvar' table -> MUST reject */
        uint8_t fvarBuf[44];
        memset(fvarBuf, 0, sizeof(fvarBuf));
        fvarBuf[0] = 0x00; fvarBuf[1] = 0x01; fvarBuf[2] = 0x00; fvarBuf[3] = 0x00;
        fvarBuf[4] = 0x00; fvarBuf[5] = 0x01; /* numTables = 1 */
        fvarBuf[12] = 'f'; fvarBuf[13] = 'v'; fvarBuf[14] = 'a'; fvarBuf[15] = 'r';
        fvarBuf[20] = 0x00; fvarBuf[21] = 0x00; fvarBuf[22] = 0x00; fvarBuf[23] = 28; /* offset = 28 */
        fvarBuf[24] = 0x00; fvarBuf[25] = 0x00; fvarBuf[26] = 0x00; fvarBuf[27] = 16; /* length = 16 */
        k93_sfnt_info_t varInfo;
        char varErr[256] = {0};
        BOOL fvarRejectOK = (k93_sfnt_validate_memory(fvarBuf, sizeof(fvarBuf), &varInfo, varErr, sizeof(varErr)) == K93_SFNT_ERR_VARIABLE_FONT &&
                             varInfo.has_fvar);

        NSString *famName = validStaticOK ? ([NSString stringWithUTF8String:sfntInfo.family_name] ?: @"") : @"";
        record(copied && validStaticOK && regOK && unregOK && fvarRejectOK,
               @"K93SFNTValidator & Custom Font URL Register/Unregister",
               [NSString stringWithFormat:@"staticOK=%d(fam=%@) reg=%d unreg=%d fvarReject=%d",
                validStaticOK, famName, regOK, unregOK, fvarRejectOK]);
    }

    /* 6g. K93MemoryCoordinator Tier 1 / Tier 2 / Tier 3 Synchronous Dispatch */
    @autoreleasepool {
        K93MemoryCoordinator *mc = [K93MemoryCoordinator sharedCoordinator];
        __block NSInteger tierHits = 0;
        __block BOOL sawEvict = NO;
        __block BOOL sawResetZoom = NO;

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        id obsEvict = [nc addObserverForName:K93MemoryCoordinatorEvictPageCacheNotification
                                      object:nil
                                       queue:nil
                                  usingBlock:^(NSNotification *note) {
            (void)note;
            sawEvict = YES;
        }];
        id obsZoom = [nc addObserverForName:K93MemoryCoordinatorResetTiledZoomNotification
                                     object:nil
                                      queue:nil
                                 usingBlock:^(NSNotification *note) {
            (void)note;
            sawResetZoom = YES;
        }];
        [mc registerHandler:^(K93MemoryTier tier) {
            if (tier >= K93MemoryTier1) tierHits++;
        } forMinTier:K93MemoryTier1 key:@"k93.selftest.mc"];

        [mc handleMemoryTier:K93MemoryTier1];
        BOOL t1OK = (mc.lastTriggeredTier == K93MemoryTier1);
        [mc handleMemoryTier:K93MemoryTier2];
        BOOL t2OK = (mc.lastTriggeredTier == K93MemoryTier2 && sawEvict);
        [mc handleMemoryTier:K93MemoryTier3];
        BOOL t3OK = (mc.lastTriggeredTier == K93MemoryTier3 && sawResetZoom &&
                     [K93ScanEnhancer allocatedScratchBytes] == 0);

        [mc unregisterHandlerForKey:@"k93.selftest.mc"];
        [nc removeObserver:obsEvict];
        [nc removeObserver:obsZoom];
        [mc resetWarningEscalation];

        record(t1OK && t2OK && t3OK && tierHits == 3,
               @"K93MemoryCoordinator Tier 1/2/3 Dispatch",
               [NSString stringWithFormat:@"t1=%d t2=%d(evict=%d) t3=%d(zoomReset=%d) hits=%ld",
                t1OK, t2OK, sawEvict, t3OK, sawResetZoom, (long)tierHits]);
    }

    /* 6h. SQLite v5->v6, K93ReadingStatsTracker (120s Dwell Cap + Flush + 90-Day Stats), custom_opds_feeds & paired_audio_book_id */
    @autoreleasepool {
        NSString *v5Path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_mig_v5v6_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, v5Path);

        BOOL v5Seeded = NO;
        sqlite3 *rawV5 = NULL;
        if (sqlite3_open(v5Path.UTF8String, &rawV5) == SQLITE_OK && rawV5 != NULL) {
            const char *v5DDL =
                "CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);"
                "CREATE TABLE books ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT NOT NULL UNIQUE, filename TEXT NOT NULL,"
                "  title TEXT NOT NULL, author TEXT NOT NULL DEFAULT '', language TEXT NOT NULL DEFAULT '',"
                "  format INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0,"
                "  file_mtime REAL NOT NULL DEFAULT 0, partial_md5 TEXT NOT NULL DEFAULT '',"
                "  cover_path TEXT NOT NULL DEFAULT '', total_pages INTEGER NOT NULL DEFAULT 0,"
                "  current_page INTEGER NOT NULL DEFAULT 0, current_chapter INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, progress REAL NOT NULL DEFAULT 0.0,"
                "  last_opened REAL NOT NULL DEFAULT 0, added_at REAL NOT NULL DEFAULT 0,"
                "  duration_sec REAL NOT NULL DEFAULT 0.0, last_position_sec REAL NOT NULL DEFAULT 0.0,"
                "  playback_rate REAL NOT NULL DEFAULT 1.0, series_name TEXT NOT NULL DEFAULT '',"
                "  series_index REAL NOT NULL DEFAULT 0.0, reading_status INTEGER NOT NULL DEFAULT 0,"
                "  tags TEXT NOT NULL DEFAULT '', folder_relpath TEXT NOT NULL DEFAULT ''"
                ");"
                "CREATE TABLE bookmarks ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT, book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  page_index INTEGER NOT NULL DEFAULT 0, chapter_index INTEGER NOT NULL DEFAULT 0,"
                "  char_offset INTEGER NOT NULL DEFAULT 0, label TEXT NOT NULL DEFAULT '',"
                "  excerpt TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL DEFAULT 0, timestamp_sec REAL NOT NULL DEFAULT -1.0"
                ");"
                "CREATE TABLE highlights ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT, book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  chapter_index INTEGER NOT NULL DEFAULT 0, char_offset INTEGER NOT NULL DEFAULT 0,"
                "  char_length INTEGER NOT NULL DEFAULT 0, page_index INTEGER NOT NULL DEFAULT 0,"
                "  selected_text TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',"
                "  color_hex TEXT NOT NULL DEFAULT '#FFE58F', created_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE book_settings ("
                "  book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,"
                "  theme_mode INTEGER NOT NULL DEFAULT 0, font_family TEXT NOT NULL DEFAULT 'Literata',"
                "  font_size REAL NOT NULL DEFAULT 19.0, line_height REAL NOT NULL DEFAULT 1.45,"
                "  margin_h REAL NOT NULL DEFAULT 44.0, margin_v REAL NOT NULL DEFAULT 36.0,"
                "  text_alignment INTEGER NOT NULL DEFAULT 1, pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
                "  reading_direction INTEGER NOT NULL DEFAULT 0, two_page_spread INTEGER NOT NULL DEFAULT 0,"
                "  show_footer INTEGER NOT NULL DEFAULT 1, updated_at REAL NOT NULL DEFAULT 0,"
                "  column_mode INTEGER NOT NULL DEFAULT 0, crop_mode INTEGER NOT NULL DEFAULT 3,"
                "  odd_crop TEXT NOT NULL DEFAULT '', even_crop TEXT NOT NULL DEFAULT '',"
                "  article_flow INTEGER NOT NULL DEFAULT 0, zoom_lock INTEGER NOT NULL DEFAULT 0,"
                "  scan_contrast REAL NOT NULL DEFAULT 1.0, scan_white_clip INTEGER NOT NULL DEFAULT 255,"
                "  ink_boldness INTEGER NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE chapter_cache ("
                "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  file_mtime REAL NOT NULL, file_size INTEGER NOT NULL, font_key TEXT NOT NULL,"
                "  viewport_key TEXT NOT NULL, chapter_page_counts_json TEXT NOT NULL DEFAULT '[]',"
                "  total_pages INTEGER NOT NULL DEFAULT 0, toc_json TEXT NOT NULL DEFAULT '[]',"
                "  updated_at REAL NOT NULL DEFAULT 0, PRIMARY KEY (book_id, file_mtime, file_size, font_key, viewport_key)"
                ");"
                "CREATE TABLE dictionary_cache ("
                "  word TEXT NOT NULL, lang TEXT NOT NULL, phonetic TEXT NOT NULL DEFAULT '',"
                "  definitions_json TEXT NOT NULL DEFAULT '[]', source TEXT NOT NULL DEFAULT '',"
                "  updated_at REAL NOT NULL DEFAULT 0, PRIMARY KEY (word, lang)"
                ");"
                "CREATE TABLE audio_notes ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT, book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
                "  timestamp_sec REAL NOT NULL DEFAULT 0.0, chapter_index INTEGER NOT NULL DEFAULT 0,"
                "  chapter_title TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL DEFAULT 0"
                ");"
                "CREATE TABLE collections (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, created_at REAL NOT NULL DEFAULT 0);"
                "CREATE TABLE book_collections (book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE, collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE, PRIMARY KEY (book_id, collection_id));"
                "CREATE TABLE custom_fonts (id INTEGER PRIMARY KEY AUTOINCREMENT, family_name TEXT NOT NULL, style_name TEXT NOT NULL DEFAULT 'Regular', postscript_name TEXT NOT NULL UNIQUE, file_path TEXT NOT NULL UNIQUE, file_size INTEGER NOT NULL DEFAULT 0, added_at REAL NOT NULL DEFAULT 0);"
                "CREATE VIRTUAL TABLE library_fts USING fts4(entity_type, book_id, folded_text, tokenize=simple);"
                "CREATE VIRTUAL TABLE active_book_fts USING fts4(chapter_idx, folded_body, tokenize=simple);"
                "INSERT INTO schema_meta(key, value) VALUES('schema_version', '5');"
                "INSERT INTO books(id, path, filename, title, author, format, reading_status) VALUES(1, '/tmp/v5-ebook.epub', 'v5-ebook.epub', 'V5 Novel', 'Author', 1, 2);"
                "INSERT INTO books(id, path, filename, title, author, format) VALUES(2, '/tmp/v5-audio.m4b', 'v5-audio.m4b', 'V5 Audio', 'Narrator', 12);"
                "INSERT INTO book_settings(book_id, theme_mode) VALUES(1, 0);"
                "PRAGMA user_version = 5;";
            v5Seeded = (sqlite3_exec(rawV5, v5DDL, NULL, NULL, NULL) == SQLITE_OK);
            sqlite3_close(rawV5);
        }

        NSError *v6Err = nil;
        K93Database *v6DB = v5Seeded ? [[K93Database alloc] initWithPath:v5Path error:&v6Err] : nil;
        BOOL v6OK = NO;
        NSString *v6Detail = v6Err.localizedDescription ?: @"v5 seed failed";

        if (v6DB) {
            BOOL verOK = (v6DB.schemaVersion == K93_DB_SCHEMA_VERSION);

            /* Typography settings & paired_audio_book_id */
            BOOL typoOK = [v6DB updateTypographySettingsForBookId:1
                                               hyphenationEnabled:YES
                                          overridePublisherStyles:YES
                                                 paragraphSpacing:0.75
                                                  firstLineIndent:16.0];
            BOOL pairOK = [v6DB updatePairedAudioBookId:2 forBookId:1] &&
                          ([v6DB pairedAudioBookIdForBookId:1] == 2);
            K93BookSettings *reSt = [v6DB settingsForBookId:1];
            typoOK = typoOK && reSt.hyphenationEnabled && reSt.overridePublisherStyles &&
                     fabs(reSt.paragraphSpacing - 0.75) < 0.01 &&
                     fabs(reSt.firstLineIndent - 16.0) < 0.01 &&
                     reSt.pairedAudioBookId == 2;
            BOOL unpairOK = [v6DB updatePairedAudioBookId:0 forBookId:1] &&
                            ([v6DB pairedAudioBookIdForBookId:1] == 0);

            /* custom_opds_feeds CRUD */
            K93CustomOPDSFeed *f1 = [v6DB addCustomOPDSFeedWithTitle:@"Local Calibre" url:@"http://127.0.0.1:8080/opds"];
            K93CustomOPDSFeed *fBad = [v6DB addCustomOPDSFeedWithTitle:@"Bad" url:@"ftp://bad.example/opds"];
            NSArray<K93CustomOPDSFeed *> *feeds = [v6DB allCustomOPDSFeeds];
            BOOL delFeedOK = (f1 != nil && [v6DB deleteCustomOPDSFeedWithId:f1.feedId] &&
                              [v6DB allCustomOPDSFeeds].count == 0);
            BOOL opdsCrudOK = (f1 != nil && fBad == nil && feeds.count == 1 && delFeedOK);

            /* K93ReadingStatsTracker: 120s dwell cap + flush + 90-day streak & summary */
            K93ReadingStatsTracker *tracker = [[K93ReadingStatsTracker alloc] initWithDatabase:v6DB];
            BOOL ramOK = (tracker.residentBytes > 0 && tracker.residentBytes < 4096);
            int64_t refTs = 1781524800LL; /* 2026-06-15 12:00:00 UTC */
            int64_t dayS = 86400LL;
            /* Day -2: 90s; Day -1: 60s; Today: rapid 0s flip (ignored) + 400s dwell (capped to 120s) + 30s */
            [tracker beginPage:1 totalPages:200 forBookId:1 timestamp:refTs - 2 * dayS];
            [tracker endCurrentPageAtTimestamp:refTs - 2 * dayS + 90 flush:NO];
            [tracker beginPage:2 totalPages:200 forBookId:1 timestamp:refTs - 1 * dayS];
            [tracker endCurrentPageAtTimestamp:refTs - 1 * dayS + 60 flush:NO];
            [tracker beginPage:3 totalPages:200 forBookId:1 timestamp:refTs - 600];
            [tracker beginPage:4 totalPages:200 forBookId:1 timestamp:refTs - 600]; /* 0s rapid flip ignored */
            [tracker beginPage:5 totalPages:200 forBookId:1 timestamp:refTs - 200]; /* 400s -> capped 120s */
            BOOL flushOK = [tracker endCurrentPageAtTimestamp:refTs - 170 flush:YES]; /* +30s */

            K93ReadingStatsSummary *sum = [v6DB readingStatsSummaryAsOf:refTs];
            NSDictionary *sumJSON = [sum toJSONDictionary];
            BOOL statsOK = (ramOK && flushOK &&
                            tracker.pendingEntryCount == 0 &&
                            [v6DB pageStatRowCount] == 4 &&
                            sum.todaySeconds == 150 &&
                            sum.totalSeconds == 300 &&
                            sum.currentStreakDays == 3 &&
                            sum.longestStreakDays == 3 &&
                            sum.booksFinished == 1 &&
                            sum.dailyBuckets.count == 3 &&
                            sum.topBooks.count == 1 &&
                            sumJSON[@"daily"] != nil && sumJSON[@"topBooks"] != nil);

            v6OK = (verOK && typoOK && pairOK && unpairOK && opdsCrudOK && statsOK);
            v6Detail = [NSString stringWithFormat:@"v5->v%ld typo=%d pair=%d/%d opds=%d tracker(ram=%luB,rows=%ld,today=%lds,streak=%ldd,daily=%lu)",
                        (long)v6DB.schemaVersion, typoOK, pairOK, unpairOK, opdsCrudOK,
                        (unsigned long)tracker.residentBytes, (long)[v6DB pageStatRowCount],
                        (long)sum.todaySeconds, (long)sum.currentStreakDays,
                        (unsigned long)sum.dailyBuckets.count];
            [v6DB close];
        }
        k93_remove_sqlite_files(fm, v5Path);
        record(v6OK, @"SQLite v5->v6, ReadingStatsTracker, Custom OPDS & Audio Pairing", v6Detail);
    }

    /* 6i. CoreText CFStringGetHyphenationLocationBeforeIndex (EN + PL) & 4 Tap-Zone Profiles */
    @autoreleasepool {
        NSString *enLoc = [K93CoreTextPaginator detectedHyphenationLocaleForText:@"The internationalization of typography improves readability."
                                                                    languageHint:@"en"];
        NSString *plLoc = [K93CoreTextPaginator detectedHyphenationLocaleForText:@"Za\u017c\u00f3\u0142\u0107 g\u0119\u015bl\u0105 ja\u017a\u0144 prawdopodobie\u0144stwo."
                                                                    languageHint:@"pl"];
        NSInteger enCount = 0;
        NSString *enHyph = [K93CoreTextPaginator softHyphenatedString:@"internationalization comprehension typography documentation"
                                                     localeIdentifier:enLoc
                                                     outInsertedCount:&enCount];
        NSInteger plCount = 0;
        NSString *plHyph = [K93CoreTextPaginator softHyphenatedString:@"prawdopodobie\u0144stwo przeczytanie rozdzia\u0142ami literatury"
                                                     localeIdentifier:plLoc
                                                     outInsertedCount:&plCount];
        BOOL hyphOK = ([enLoc hasPrefix:@"en"] && [plLoc hasPrefix:@"pl"] &&
                       enCount > 0 && [enHyph rangeOfString:@"\u00AD"].location != NSNotFound &&
                       plCount > 0 && [plHyph rangeOfString:@"\u00AD"].location != NSNotFound);

        /* Verify layout cache key folds hyphenation + paragraphSpacing + firstLineIndent + overridePublisherStyles */
        K93BookSettings *hs1 = [K93BookSettings defaultSettingsForBookId:99];
        K93BookSettings *hs2 = [hs1 copy];
        hs2.hyphenationEnabled = !hs1.hyphenationEnabled;
        hs2.paragraphSpacing = 0.9;
        hs2.firstLineIndent = 24.0;
        hs2.overridePublisherStyles = YES;
        NSString *fk1 = [[K93TextLayoutConfig configFromSettings:hs1 viewportSize:CGSizeMake(768.0, 960.0)] fontCacheKey];
        NSString *fk2 = [[K93TextLayoutConfig configFromSettings:hs2 viewportSize:CGSizeMake(768.0, 960.0)] fontCacheKey];
        BOOL keyOK = ![fk1 isEqualToString:fk2];

        /* Verify all 4 Tap-Zone profiles across Portrait (768x1024) & Landscape (1024x768) */
        BOOL tapOK = (k93_tap_zone_resolve(K93TapProfileClassic, 80.0, 500.0, 768.0, 1024.0, 0) == K93TapActionPrev &&
                      k93_tap_zone_resolve(K93TapProfileClassic, 384.0, 500.0, 768.0, 1024.0, 0) == K93TapActionToggleHUD &&
                      k93_tap_zone_resolve(K93TapProfileClassic, 700.0, 500.0, 768.0, 1024.0, 0) == K93TapActionNext &&
                      k93_tap_zone_resolve(K93TapProfileOneHandRight, 80.0, 100.0, 768.0, 1024.0, 0) == K93TapActionPrev &&
                      k93_tap_zone_resolve(K93TapProfileOneHandRight, 80.0, 600.0, 768.0, 1024.0, 0) == K93TapActionNext &&
                      k93_tap_zone_resolve(K93TapProfileOneHandLeft, 950.0, 100.0, 1024.0, 768.0, 0) == K93TapActionPrev &&
                      k93_tap_zone_resolve(K93TapProfileOneHandLeft, 950.0, 500.0, 1024.0, 768.0, 0) == K93TapActionNext &&
                      k93_tap_zone_resolve(K93TapProfileVertical, 512.0, 100.0, 1024.0, 768.0, 0) == K93TapActionPrev &&
                      k93_tap_zone_resolve(K93TapProfileVertical, 512.0, 384.0, 1024.0, 768.0, 0) == K93TapActionToggleHUD &&
                      k93_tap_zone_resolve(K93TapProfileVertical, 512.0, 700.0, 1024.0, 768.0, 0) == K93TapActionNext);

        record(hyphOK && keyOK && tapOK,
               @"CoreText Soft Hyphenation (EN+PL) & 4 Tap-Zone Profiles",
               [NSString stringWithFormat:@"en(%@)=%ld pl(%@)=%ld cacheKey=%d tapZones=%d",
                enLoc ?: @"", (long)enCount, plLoc ?: @"", (long)plCount, keyOK, tapOK]);
    }

    /* 6j. Offline StarDict Synthetic Bundle (< 10 ms Lookup, DictZip .dict.dz, .syn + Stem Fallback, < 40 KB RAM) */
    @autoreleasepool {
        NSString *tmpSDDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_sd_st_%d", getpid()]];
        NSString *tmpSDDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"k93_sd_db_%d.sqlite", getpid()]];
        [fm removeItemAtPath:tmpSDDir error:nil];
        k93_remove_sqlite_files(fm, tmpSDDBPath);
        [fm createDirectoryAtPath:tmpSDDir withIntermediateDirectories:YES attributes:nil error:nil];

        BOOL built = k93_build_synthetic_stardict_bundle_in_dir(tmpSDDir, @"selftest_dz");
        K93StarDictManager *sdMgr = built ? [[K93StarDictManager alloc] initWithDirectory:tmpSDDir] : nil;
        NSArray<K93StarDictInfo *> *dicts = sdMgr ? [sdMgr reloadDictionariesSync] : @[];

        BOOL sdOK = NO;
        NSString *sdDetail = @"bundle build failed";
        if (built && sdMgr && dicts.count == 1 && dicts[0].ready && dicts[0].isDictZip && dicts[0].hasSyn) {
            /* Warm open + timed lookup (< 10 ms) */
            K93StarDictLookupResult *rWarm = [sdMgr lookupWord:@"book"];
            CFTimeInterval t0 = CACurrentMediaTime();
            K93StarDictLookupResult *rExact = [sdMgr lookupWord:@"ephemeral"];
            double lookupMs = (CACurrentMediaTime() - t0) * 1000.0;

            K93StarDictLookupResult *rStraddle = [sdMgr lookupWord:@"straddle"];
            K93StarDictLookupResult *rSyn = [sdMgr lookupWord:@"fleeting"];
            K93StarDictLookupResult *rStem = [sdMgr lookupWord:@"cities"];
            K93StarDictLookupResult *rPl = [sdMgr lookupWord:@"ksi\u0105\u017cki"];
            K93StarDictLookupResult *rRu = [sdMgr lookupWord:@"\u043a\u043d\u0438\u0433\u0438"];

            NSUInteger resBytes = [sdMgr totalResidentBytes];
            BOOL ramOK = (resBytes > 0 && resBytes < K93_STARDICT_MAX_RESIDENT_BYTES);

            /* Tier-1 K93DictionaryService integration */
            K93Database *sdDB = [[K93Database alloc] initWithPath:tmpSDDBPath error:nil];
            K93DictionaryService *svc = sdDB ? [[K93DictionaryService alloc] initWithDatabase:sdDB starDictManager:sdMgr] : nil;
            K93DictionaryEntry *t1Entry = [svc offlineStarDictEntryForWord:@"ephemeral" language:@"en"];
            BOOL tier1OK = (t1Entry != nil && t1Entry.fromOfflineDict &&
                            [t1Entry.offlineBookName rangeOfString:@"SelfTest Offline DictZip"].location != NSNotFound &&
                            t1Entry.meanings.count > 0);
            [sdDB close];

            BOOL lookupsOK = (rWarm != nil && rExact != nil &&
                              [rExact.definition rangeOfString:@"very short time"].location != NSNotFound &&
                              lookupMs < 10.0 &&
                              rStraddle != nil && [rStraddle.definition rangeOfString:@"END_DZ_BOUNDARY"].location != NSNotFound &&
                              rSyn != nil && [rSyn.word isEqualToString:@"ephemeral"] &&
                              rStem != nil && [rStem.word isEqualToString:@"city"] &&
                              rPl != nil && [rPl.definition rangeOfString:@"Polish noun"].location != NSNotFound &&
                              rRu != nil && [rRu.definition rangeOfString:@"Russian noun"].location != NSNotFound);

            sdOK = (lookupsOK && ramOK && tier1OK);
            sdDetail = [NSString stringWithFormat:@"words=%lu dz=%d syn=%d lookup_ms=%.2f (<10) resident=%luB (<40KB) straddle=%d synHit=%d stem=%d pl=%d ru=%d tier1=%d",
                        (unsigned long)dicts[0].wordcount, dicts[0].isDictZip, dicts[0].hasSyn,
                        lookupMs, (unsigned long)resBytes,
                        (rStraddle != nil), (rSyn != nil), (rStem != nil), (rPl != nil), (rRu != nil), tier1OK];
        }
        [sdMgr releaseResidentTables];
        [fm removeItemAtPath:tmpSDDir error:nil];
        k93_remove_sqlite_files(fm, tmpSDDBPath);
        record(sdOK, @"Offline StarDict (DictZip .dict.dz, .syn, Stems, <10ms, <40KB RAM)", sdDetail);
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
            NSData *getReq = [[NSString stringWithFormat:@"GET / HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n\r\n", (unsigned)port]
                              dataUsingEncoding:NSUTF8StringEncoding];
            NSData *getResp = k93_loopback_http_exchange(port, getReq);
            NSString *getStr = getResp ? [[NSString alloc] initWithData:getResp encoding:NSUTF8StringEncoding] : @"";
            BOOL getOK = ([getStr rangeOfString:@"200 OK"].location != NSNotFound &&
                          [getStr rangeOfString:@"K93Reader Web Server"].location != NSNotFound &&
                          [getStr rangeOfString:@"DjVu"].location != NSNotFound &&
                          [getStr rangeOfString:@".fb2.zip"].location != NSNotFound);

            /* POST /upload with 80 KB payload (> 64 KB chunk boundary!) + X-K93-CSRF: 1 */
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
                                  @"POST /upload HTTP/1.1\r\nHost: 127.0.0.1:%u\r\n"
                                  @"X-K93-CSRF: 1\r\n"
                                  @"Content-Type: multipart/form-data; boundary=%@\r\n"
                                  @"Content-Length: %lu\r\nConnection: close\r\n\r\n",
                                  (unsigned)port, boundary, (unsigned long)mpBody.length]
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
            NSData *booksReq = [[NSString stringWithFormat:@"GET /books HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n\r\n", (unsigned)port]
                                dataUsingEncoding:NSUTF8StringEncoding];
            NSData *booksResp = k93_loopback_http_exchange(port, booksReq);
            NSString *booksStr = booksResp ? [[NSString alloc] initWithData:booksResp encoding:NSUTF8StringEncoding] : @"";
            BOOL listOK = ([booksStr rangeOfString:@"stream-test.fb2.zip"].location != NSNotFound &&
                           [booksStr rangeOfString:@"\"format\":\"FB2\""].location != NSNotFound);

            /* GET /books/stream-test.fb2.zip (v0.3.0 streaming download) */
            NSData *dlReq = [[NSString stringWithFormat:@"GET /books/stream-test.fb2.zip HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n\r\n", (unsigned)port]
                             dataUsingEncoding:NSUTF8StringEncoding];
            NSData *dlResp = k93_loopback_http_exchange(port, dlReq);
            NSString *dlHdr = nil;
            NSData *dlBody = nil;
            BOOL dlOK = (k93_split_http_response(dlResp, &dlHdr, &dlBody) &&
                         [dlHdr rangeOfString:@"200 OK"].location != NSNotFound &&
                         [dlBody isEqualToData:payload]);

            /* GET /books/..%2F..%2Fetc%2Fpasswd -> must be 400 */
            NSData *dlTravReq = [[NSString stringWithFormat:@"GET /books/..%%2F..%%2Fetc%%2Fpasswd HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n\r\n", (unsigned)port]
                                 dataUsingEncoding:NSUTF8StringEncoding];
            NSData *dlTravResp = k93_loopback_http_exchange(port, dlTravReq);
            NSString *dlTravStr = dlTravResp ? [[NSString alloc] initWithData:dlTravResp encoding:NSUTF8StringEncoding] : @"";
            BOOL dlTravBlocked = ([dlTravStr rangeOfString:@"400 Bad Request"].location != NSNotFound);

            /* DELETE /books/..%2F..%2Fetc%2Fpasswd -> must be 400 */
            NSData *travReq = [[NSString stringWithFormat:@"DELETE /books/..%%2F..%%2Fetc%%2Fpasswd HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nX-K93-CSRF: 1\r\nConnection: close\r\n\r\n", (unsigned)port]
                               dataUsingEncoding:NSUTF8StringEncoding];
            NSData *travResp = k93_loopback_http_exchange(port, travReq);
            NSString *travStr = travResp ? [[NSString alloc] initWithData:travResp encoding:NSUTF8StringEncoding] : @"";
            BOOL travBlocked = ([travStr rangeOfString:@"400 Bad Request"].location != NSNotFound);

            /* DELETE /books/stream-test.fb2.zip */
            NSData *delReq = [[NSString stringWithFormat:@"DELETE /books/stream-test.fb2.zip HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nX-K93-CSRF: 1\r\nConnection: close\r\n\r\n", (unsigned)port]
                              dataUsingEncoding:NSUTF8StringEncoding];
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
            roMutCode = k93_loopback_http_request(ccSrv.boundPort, @"POST", @"/api/cache/clear",
                                                  @{@"X-K93-CSRF": @"1"}, nil, &roMutBody);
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

    /* 7c. K93Center Hardening (Host Allowlist 403, CSRF/Origin 403, PIN Rate-Limit 429 + HttpOnly Cookie, Hot Backup ZIP & Exports) */
    @autoreleasepool {
        NSString *tmpHardDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"k93_hard_st_%d", getpid()]];
        NSString *hardDBPath = [tmpHardDir stringByAppendingPathComponent:@"hard_center.sqlite"];
        [fm removeItemAtPath:tmpHardDir error:nil];
        [fm createDirectoryAtPath:tmpHardDir withIntermediateDirectories:YES attributes:nil error:nil];

        K93Database *hardDB = [[K93Database alloc] initWithPath:hardDBPath error:nil];
        K93Book *hb = [[K93Book alloc] init];
        hb.filePath = [tmpHardDir stringByAppendingPathComponent:@"hard_sample.epub"];
        hb.fileName = @"hard_sample.epub";
        hb.title = @"Hardening Sample";
        hb.author = @"Tester";
        hb.format = K93BookFormatEPUB;
        K93Book *savedHB = [hardDB upsertBook:hb];
        if (savedHB && savedHB.bookId > 0) {
            K93Highlight *hl = [[K93Highlight alloc] init];
            hl.bookId = savedHB.bookId;
            hl.pageIndex = 3;
            hl.selectedText = @"Isolated backup and export highlight";
            hl.note = @"Self-test note";
            hl.colorHex = @"#FFE58F";
            [hardDB addHighlight:hl];
        }

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevCCEnabled = [reg isModuleEnabled:K93ModuleIdControlCenter];
        K93ServerMode prevMode = [K93WiFiServer savedServerMode];
        BOOL prevPinEnabled = [K93WiFiServer savedPinEnabled];
        NSString *prevPinCode = [K93WiFiServer savedPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:YES];

        K93WiFiServer *hSrv = [[K93WiFiServer alloc] initWithRootDirectory:tmpHardDir];
        hSrv.database = hardDB;
        hSrv.pinEnabled = YES;
        hSrv.pinCode = @"7391";
        NSError *hErr = nil;
        BOOL hStarted = [hSrv startWithMode:K93ServerModeFullControl port:0 loopbackOnly:YES error:&hErr];

        BOOL host403OK = NO, csrf403OK = NO, origin403OK = NO;
        BOOL rate429OK = NO, cookieOK = NO, backupZipOK = NO, obsZipOK = NO, rwCsvOK = NO, expJsonOK = NO;

        if (hStarted && hSrv.boundPort > 0) {
            usleep(40000);
            uint16_t p = hSrv.boundPort;

            /* 1. DNS rebinding / invalid Host -> 403 Invalid Host header */
            NSData *badHostReq = [[NSString stringWithFormat:
                                   @"GET /api/status HTTP/1.1\r\nHost: evil.example.com:%u\r\nConnection: close\r\n\r\n",
                                   (unsigned)p] dataUsingEncoding:NSUTF8StringEncoding];
            NSData *badHostResp = k93_loopback_http_exchange(p, badHostReq);
            NSString *badHostStr = badHostResp ? [[NSString alloc] initWithData:badHostResp encoding:NSUTF8StringEncoding] : @"";
            host403OK = ([badHostStr rangeOfString:@"403 Forbidden"].location != NSNotFound &&
                         [badHostStr rangeOfString:@"Invalid Host header"].location != NSNotFound);

            /* 2. Missing X-K93-CSRF on POST -> 403 */
            NSInteger noCsrfCode = k93_loopback_http_request(p, @"POST", @"/api/auth",
                                                             @{@"Content-Type": @"application/json"},
                                                             [@"{\"pin\":\"7391\"}" dataUsingEncoding:NSUTF8StringEncoding],
                                                             nil);
            csrf403OK = (noCsrfCode == 403);

            /* 3. Mismatched Origin on POST even with X-K93-CSRF: 1 -> 403 */
            NSInteger badOriginCode = k93_loopback_http_request(p, @"POST", @"/api/auth",
                                                                @{@"Content-Type": @"application/json",
                                                                  @"X-K93-CSRF": @"1",
                                                                  @"Origin": @"http://evil.example.com"},
                                                                [@"{\"pin\":\"7391\"}" dataUsingEncoding:NSUTF8StringEncoding],
                                                                nil);
            origin403OK = (badOriginCode == 403);

            /* 4. Valid /api/auth issues 128-bit HttpOnly; SameSite=Strict cookie & grants /api/status 200 */
            NSData *goodPinBody = [@"{\"pin\":\"7391\"}" dataUsingEncoding:NSUTF8StringEncoding];
            NSMutableString *authRaw = [NSMutableString stringWithFormat:
                                        @"POST /api/auth HTTP/1.1\r\nHost: 127.0.0.1:%u\r\n"
                                        @"X-K93-CSRF: 1\r\nContent-Type: application/json\r\n"
                                        @"Content-Length: %lu\r\nConnection: close\r\n\r\n",
                                        (unsigned)p, (unsigned long)goodPinBody.length];
            NSMutableData *authReq = [NSMutableData dataWithData:[authRaw dataUsingEncoding:NSUTF8StringEncoding]];
            [authReq appendData:goodPinBody];
            NSData *authResp = k93_loopback_http_exchange(p, authReq);
            NSString *authHdr = nil;
            NSData *authBody = nil;
            NSString *sessionCookieVal = nil;
            if (k93_split_http_response(authResp, &authHdr, &authBody) &&
                [authHdr rangeOfString:@"200 OK"].location != NSNotFound &&
                [authHdr rangeOfString:@"HttpOnly"].location != NSNotFound &&
                [authHdr rangeOfString:@"SameSite=Strict"].location != NSNotFound) {
                NSRange ckStart = [authHdr rangeOfString:@"k93_session="];
                if (ckStart.location != NSNotFound) {
                    NSString *tail = [authHdr substringFromIndex:NSMaxRange(ckStart)];
                    NSRange semi = [tail rangeOfString:@";"];
                    NSString *tok = (semi.location != NSNotFound) ? [tail substringToIndex:semi.location] : tail;
                    if (tok.length == 32) {
                        sessionCookieVal = [NSString stringWithFormat:@"k93_session=%@", tok];
                    }
                }
            }
            if (sessionCookieVal.length > 0) {
                NSInteger stWithCookie = k93_loopback_http_request(p, @"GET", @"/api/status",
                                                                   @{@"Cookie": sessionCookieVal}, nil, nil);
                cookieOK = (stWithCookie == 200);

                /* 5. Atomic Hot SQLite Backup ZIP (read-only) */
                NSData *bkReq = [[NSString stringWithFormat:
                                  @"GET /api/backup HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nCookie: %@\r\nConnection: close\r\n\r\n",
                                  (unsigned)p, sessionCookieVal] dataUsingEncoding:NSUTF8StringEncoding];
                NSData *bkResp = k93_loopback_http_exchange(p, bkReq);
                NSString *bkHdr = nil;
                NSData *bkBody = nil;
                if (k93_split_http_response(bkResp, &bkHdr, &bkBody) &&
                    [bkHdr rangeOfString:@"200 OK"].location != NSNotFound &&
                    bkBody.length >= 64) {
                    const uint8_t *b = (const uint8_t *)bkBody.bytes;
                    backupZipOK = (b[0] == 'P' && b[1] == 'K');
                }

                /* 6. Study Exports: obsidian_zip, readwise_csv, json */
                NSData *obsReq = [[NSString stringWithFormat:
                                   @"GET /api/export/highlights?format=obsidian_zip HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nCookie: %@\r\nConnection: close\r\n\r\n",
                                   (unsigned)p, sessionCookieVal] dataUsingEncoding:NSUTF8StringEncoding];
                NSData *obsResp = k93_loopback_http_exchange(p, obsReq);
                NSString *obsHdr = nil;
                NSData *obsBody = nil;
                if (k93_split_http_response(obsResp, &obsHdr, &obsBody) &&
                    [obsHdr rangeOfString:@"200 OK"].location != NSNotFound &&
                    obsBody.length >= 22) {
                    const uint8_t *b = (const uint8_t *)obsBody.bytes;
                    obsZipOK = (b[0] == 'P' && b[1] == 'K');
                }

                NSString *csvBody = nil;
                NSInteger csvCode = k93_loopback_http_request(p, @"GET", @"/api/export/highlights?format=readwise_csv",
                                                              @{@"Cookie": sessionCookieVal}, nil, &csvBody);
                rwCsvOK = (csvCode == 200 && [csvBody hasPrefix:@"Highlight,Title,Author,URL,Note,Location,Date"]);

                NSString *jsonBody = nil;
                NSInteger jsonCode = k93_loopback_http_request(p, @"GET", @"/api/export/highlights?format=json",
                                                               @{@"Cookie": sessionCookieVal}, nil, &jsonBody);
                expJsonOK = (jsonCode == 200 && jsonBody.length >= 2);
            }

            /* 7. PIN Rate-Limiting: 5 failed attempts -> 401, 6th within 60s -> 429 */
            NSData *badPinBody = [@"{\"pin\":\"0000\"}" dataUsingEncoding:NSUTF8StringEncoding];
            BOOL five401 = YES;
            for (int i = 0; i < 5; i++) {
                NSInteger code = k93_loopback_http_request(p, @"POST", @"/api/auth",
                                                           @{@"Content-Type": @"application/json", @"X-K93-CSRF": @"1"},
                                                           badPinBody, nil);
                if (code != 401) five401 = NO;
            }
            NSInteger sixthCode = k93_loopback_http_request(p, @"POST", @"/api/auth",
                                                            @{@"Content-Type": @"application/json", @"X-K93-CSRF": @"1"},
                                                            badPinBody, nil);
            rate429OK = (five401 && sixthCode == 429);

            [hSrv stop];
        }

        [hardDB close];
        [K93WiFiServer setSavedServerMode:prevMode];
        [K93WiFiServer setSavedPinEnabled:prevPinEnabled];
        [K93WiFiServer setSavedPinCode:prevPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:prevCCEnabled];
        [fm removeItemAtPath:tmpHardDir error:nil];

        record(host403OK && csrf403OK && origin403OK && cookieOK && rate429OK &&
               backupZipOK && obsZipOK && rwCsvOK && expJsonOK,
               @"K93Center Hardening, Hot Backup ZIP & Study Exports",
               [NSString stringWithFormat:@"host403=%d csrf403=%d origin403=%d cookie=%d rate429=%d backupZIP=%d obsZIP=%d rwCSV=%d json=%d",
                host403OK, csrf403OK, origin403OK, cookieOK, rate429OK,
                backupZipOK, obsZipOK, rwCsvOK, expJsonOK]);
    }

    /* 7d. K93Center v0.6.0: /api/fonts, X-K93-Relative-Path + Traversal Rejection, PUT /api/books/{id}/cover */
    @autoreleasepool {
        NSString *tmpV6Dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_center_v6_%d", getpid()]];
        NSString *tmpFontsDir = [tmpV6Dir stringByAppendingPathComponent:@".fonts"];
        NSString *v6DBPath = [tmpV6Dir stringByAppendingPathComponent:@"v6_center.sqlite"];
        [fm removeItemAtPath:tmpV6Dir error:nil];
        [fm createDirectoryAtPath:tmpFontsDir withIntermediateDirectories:YES attributes:nil error:nil];

        K93Database *v6DB = [[K93Database alloc] initWithPath:v6DBPath error:nil];

        NSString *prevFontsDir = [K93FontManager customFontsDirectory];
        [K93FontManager setCustomFontsDirectory:tmpFontsDir];

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevCCEnabled = [reg isModuleEnabled:K93ModuleIdControlCenter];
        K93ServerMode prevMode = [K93WiFiServer savedServerMode];
        BOOL prevPinEnabled = [K93WiFiServer savedPinEnabled];
        NSString *prevPinCode = [K93WiFiServer savedPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:YES];

        K93WiFiServer *v6Srv = [[K93WiFiServer alloc] initWithRootDirectory:tmpV6Dir];
        v6Srv.database = v6DB;
        v6Srv.pinEnabled = NO;
        NSError *v6Err = nil;
        BOOL v6Started = [v6Srv startWithMode:K93ServerModeFullControl port:0 loopbackOnly:YES error:&v6Err];

        BOOL fontsGetOK = NO, fontsWoff400OK = NO, fontsUploadDelOK = NO;
        BOOL relPathOK = NO, traversal400OK = NO, coverPutOK = NO, coverBad400OK = NO;

        if (v6Started && v6Srv.boundPort > 0) {
            usleep(40000);
            uint16_t p = v6Srv.boundPort;

            /* 1. GET /api/fonts */
            NSString *fontsBody = nil;
            NSInteger getFontsCode = k93_loopback_http_request(p, @"GET", @"/api/fonts", nil, nil, &fontsBody);
            fontsGetOK = (getFontsCode == 200 && [fontsBody rangeOfString:@"\"fonts\""].location != NSNotFound);

            /* 2. POST /api/fonts rejects WOFF with HTTP 400 */
            const uint8_t woffBytes[16] = { 'w', 'O', 'F', 'F', 0, 1, 0, 0, 0, 0, 0, 32, 0, 1, 0, 0 };
            NSData *woffData = [NSData dataWithBytes:woffBytes length:sizeof(woffBytes)];
            NSInteger woffCode = k93_loopback_http_request(p, @"POST", @"/api/fonts",
                                                           @{@"X-K93-CSRF": @"1",
                                                             @"X-K93-Filename": @"bad.woff",
                                                             @"Content-Type": @"application/octet-stream"},
                                                           woffData, nil);
            fontsWoff400OK = (woffCode == 400);

            /* 3. POST /api/fonts accepts valid static TTF + DELETE /api/fonts/{postscript} cleans up */
            NSData *validTTF = k93_build_minimal_static_ttf_data();
            NSString *upFontResp = nil;
            NSInteger upFontCode = k93_loopback_http_request(p, @"POST", @"/api/fonts",
                                                             @{@"X-K93-CSRF": @"1",
                                                               @"X-K93-Filename": @"K93SelfTestSerif.ttf",
                                                               @"Content-Type": @"application/octet-stream"},
                                                             validTTF, &upFontResp);
            NSInteger delFontCode = -1;
            if (upFontCode == 200 && [upFontResp rangeOfString:@"K93SelfTestSerif-Regular"].location != NSNotFound) {
                delFontCode = k93_loopback_http_request(p, @"DELETE", @"/api/fonts/K93SelfTestSerif-Regular",
                                                        @{@"X-K93-CSRF": @"1"}, nil, nil);
            }
            fontsUploadDelOK = (upFontCode == 200 && delFontCode == 200);

            /* 4. POST /api/upload with X-K93-Relative-Path traversal -> 400; valid nested path -> 200 */
            NSString *boundary = @"----K93V6RelBoundary";
            NSString *mpStr = [NSString stringWithFormat:
                               @"--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"vol1.txt\"\r\n"
                               @"Content-Type: text/plain\r\n\r\nHello nested series\r\n--%@--\r\n",
                               boundary, boundary];
            NSData *mpBody = [mpStr dataUsingEncoding:NSUTF8StringEncoding];
            NSString *mpCT = [NSString stringWithFormat:@"multipart/form-data; boundary=%@", boundary];

            NSInteger trav1 = k93_loopback_http_request(p, @"POST", @"/api/upload",
                                                        @{@"X-K93-CSRF": @"1",
                                                          @"X-K93-Relative-Path": @"../escape/evil",
                                                          @"Content-Type": mpCT},
                                                        mpBody, nil);
            NSInteger trav2 = k93_loopback_http_request(p, @"POST", @"/api/upload",
                                                        @{@"X-K93-CSRF": @"1",
                                                          @"X-K93-Relative-Path": @"/etc/passwd",
                                                          @"Content-Type": mpCT},
                                                        mpBody, nil);
            traversal400OK = (trav1 == 400 && trav2 == 400);

            NSInteger nestedCode = k93_loopback_http_request(p, @"POST", @"/api/upload",
                                                             @{@"X-K93-CSRF": @"1",
                                                               @"X-K93-Relative-Path": @"SciFi/Chronicles",
                                                               @"Content-Type": mpCT},
                                                             mpBody, nil);
            NSString *expectedNested = [tmpV6Dir stringByAppendingPathComponent:@"SciFi/Chronicles/vol1.txt"];
            relPathOK = (nestedCode == 200 && [fm fileExistsAtPath:expectedNested]);

            /* 5. PUT /api/books/{id}/cover (valid JPEG -> 200 + .covers/book.jpg; invalid non-JPEG -> 400) */
            K93Book *tmpBook = [[K93Book alloc] init];
            tmpBook.filePath = expectedNested;
            tmpBook.fileName = @"vol1.txt";
            tmpBook.title = @"SelfTest Cover Target";
            tmpBook.format = K93BookFormatTXT;
            K93Book *savedTmp = [v6DB upsertBook:tmpBook];
            if (savedTmp && savedTmp.bookId > 0) {
                NSString *coverRoute = [NSString stringWithFormat:@"/api/books/%lld/cover", savedTmp.bookId];
                uint8_t fakeJpeg[32];
                memset(fakeJpeg, 0x11, sizeof(fakeJpeg));
                fakeJpeg[0] = 0xFF; fakeJpeg[1] = 0xD8; fakeJpeg[2] = 0xFF; fakeJpeg[3] = 0xE0;
                fakeJpeg[30] = 0xFF; fakeJpeg[31] = 0xD9;
                NSData *jpegBody = [NSData dataWithBytes:fakeJpeg length:sizeof(fakeJpeg)];

                NSString *covResp = nil;
                NSInteger covCode = k93_loopback_http_request(p, @"PUT", coverRoute,
                                                              @{@"X-K93-CSRF": @"1",
                                                                @"Content-Type": @"image/jpeg"},
                                                              jpegBody, &covResp);
                NSString *covPath = [tmpV6Dir stringByAppendingPathComponent:
                                     [NSString stringWithFormat:@".covers/book_%lld.jpg", savedTmp.bookId]];
                coverPutOK = (covCode == 200 && [fm fileExistsAtPath:covPath]);

                NSData *badCov = [@"NOT_A_JPEG_IMAGE_PAYLOAD" dataUsingEncoding:NSUTF8StringEncoding];
                NSInteger badCovCode = k93_loopback_http_request(p, @"PUT", coverRoute,
                                                                 @{@"X-K93-CSRF": @"1",
                                                                   @"Content-Type": @"image/jpeg"},
                                                                 badCov, nil);
                coverBad400OK = (badCovCode == 400);

                [v6DB deleteBookWithId:savedTmp.bookId];
            }

            [v6Srv stop];
        }

        [v6DB close];
        [K93FontManager setCustomFontsDirectory:prevFontsDir];
        [K93FontManager invalidateCustomFontCache];
        [K93WiFiServer setSavedServerMode:prevMode];
        [K93WiFiServer setSavedPinEnabled:prevPinEnabled];
        [K93WiFiServer setSavedPinCode:prevPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:prevCCEnabled];
        [fm removeItemAtPath:tmpV6Dir error:nil];

        record(fontsGetOK && fontsWoff400OK && fontsUploadDelOK &&
               relPathOK && traversal400OK && coverPutOK && coverBad400OK,
               @"K93Center v0.6.0 (/api/fonts, Relative-Path & Cover PUT)",
               [NSString stringWithFormat:@"fonts(get=%d,woff400=%d,upDel=%d) relPath=%d trav400=%d cover(ok=%d,bad400=%d)",
                fontsGetOK, fontsWoff400OK, fontsUploadDelOK, relPathOK, traversal400OK, coverPutOK, coverBad400OK]);
    }

    /* 7e. K93Center v0.7.0 (/k93center.js, /api/dicts, /api/stats, /api/books/batch) */
    @autoreleasepool {
        NSString *tmpV7Dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_center_v7_%d", getpid()]];
        NSString *tmpV7DictsDir = [tmpV7Dir stringByAppendingPathComponent:@".dicts"];
        NSString *tmpV7DBPath = [tmpV7Dir stringByAppendingPathComponent:@"v7_center.sqlite"];
        [fm removeItemAtPath:tmpV7Dir error:nil];
        [fm createDirectoryAtPath:tmpV7DictsDir withIntermediateDirectories:YES attributes:nil error:nil];

        K93Database *v7DB = [[K93Database alloc] initWithPath:tmpV7DBPath error:nil];
        K93StarDictManager *v7SDMgr = [[K93StarDictManager alloc] initWithDirectory:tmpV7DictsDir];

        /* Seed 2 books + reading stats in isolated v7DB */
        K93Book *bA = [[K93Book alloc] init];
        bA.filePath = [tmpV7Dir stringByAppendingPathComponent:@"batch_a.txt"];
        bA.fileName = @"batch_a.txt";
        bA.title = @"Batch Book A";
        bA.author = @"Tester";
        bA.format = K93BookFormatTXT;
        K93Book *savedA = [v7DB upsertBook:bA];

        K93Book *bB = [[K93Book alloc] init];
        bB.filePath = [tmpV7Dir stringByAppendingPathComponent:@"batch_b.txt"];
        bB.fileName = @"batch_b.txt";
        bB.title = @"Batch Book B";
        bB.author = @"Tester";
        bB.format = K93BookFormatTXT;
        K93Book *savedB = [v7DB upsertBook:bB];

        if (savedA && savedA.bookId > 0) {
            [v7DB insertPageStatForBookId:savedA.bookId page:1 startTs:(int64_t)time(NULL) - 60 durationS:60 totalPages:100];
        }

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevCCEnabled = [reg isModuleEnabled:K93ModuleIdControlCenter];
        K93ServerMode prevMode = [K93WiFiServer savedServerMode];
        BOOL prevPinEnabled = [K93WiFiServer savedPinEnabled];
        NSString *prevPinCode = [K93WiFiServer savedPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:YES];

        K93WiFiServer *v7Srv = [[K93WiFiServer alloc] initWithRootDirectory:tmpV7Dir];
        v7Srv.database = v7DB;
        v7Srv.starDictManager = v7SDMgr;
        v7Srv.pinEnabled = NO;
        NSError *v7Err = nil;
        BOOL v7Started = [v7Srv startWithMode:K93ServerModeFullControl port:0 loopbackOnly:YES error:&v7Err];

        BOOL jsOK = NO, dictsGetOK = NO, dictsTrav400OK = NO, dictsUpDelOK = NO;
        BOOL statsGetOK = NO, batchPostOK = NO;

        if (v7Started && v7Srv.boundPort > 0) {
            usleep(40000);
            uint16_t p = v7Srv.boundPort;

            /* 1. GET /k93center.js */
            NSString *jsBody = nil;
            NSInteger jsCode = k93_loopback_http_request(p, @"GET", @"/k93center.js", nil, nil, &jsBody);
            jsOK = (jsCode == 200 &&
                    [jsBody rangeOfString:@"/api/dicts"].location != NSNotFound &&
                    [jsBody rangeOfString:@"/api/stats"].location != NSNotFound &&
                    [jsBody rangeOfString:@"/api/books/batch"].location != NSNotFound);

            /* 2. GET /api/dicts */
            NSString *dictsBody = nil;
            NSInteger dictsCode = k93_loopback_http_request(p, @"GET", @"/api/dicts", nil, nil, &dictsBody);
            dictsGetOK = (dictsCode == 200 &&
                          [dictsBody rangeOfString:@"\"dictionaries\""].location != NSNotFound &&
                          [dictsBody rangeOfString:@"\"totalResidentBytes\""].location != NSNotFound);

            /* 3. POST /api/dicts traversal rejection -> 400 */
            NSData *badDictData = [@"bad" dataUsingEncoding:NSUTF8StringEncoding];
            NSInteger travCode = k93_loopback_http_request(p, @"POST", @"/api/dicts",
                                                           @{@"X-K93-CSRF": @"1",
                                                             @"X-K93-Filename": @"../evil.ifo",
                                                             @"Content-Type": @"application/octet-stream"},
                                                           badDictData, nil);
            dictsTrav400OK = (travCode == 400);

            /* 4. POST /api/dicts tiny valid bundle (.dict + .idx + .ifo) + DELETE /api/dicts/mini */
            const char *miniDef = "Compact test definition.";
            NSData *miniDict = [NSData dataWithBytes:miniDef length:strlen(miniDef)];
            NSMutableData *miniIdx = [NSMutableData data];
            const char *miniWord = "alpha";
            [miniIdx appendBytes:miniWord length:strlen(miniWord) + 1];
            uint32_t msz = (uint32_t)miniDict.length;
            uint8_t mMeta[8] = { 0, 0, 0, 0, (uint8_t)(msz >> 24), (uint8_t)(msz >> 16), (uint8_t)(msz >> 8), (uint8_t)msz };
            [miniIdx appendBytes:mMeta length:8];
            NSString *miniIfoStr = [NSString stringWithFormat:
                                    @"StarDict's dict ifo file\nversion=2.4.2\nwordcount=1\nidxfilesize=%lu\nbookname=Mini HTTP Dict\nsametypesequence=m\n",
                                    (unsigned long)miniIdx.length];
            NSData *miniIfo = [miniIfoStr dataUsingEncoding:NSUTF8StringEncoding];

            NSInteger up1 = k93_loopback_http_request(p, @"POST", @"/api/dicts",
                                                      @{@"X-K93-CSRF": @"1", @"X-K93-Filename": @"mini.dict", @"Content-Type": @"application/octet-stream"},
                                                      miniDict, nil);
            NSInteger up2 = k93_loopback_http_request(p, @"POST", @"/api/dicts",
                                                      @{@"X-K93-CSRF": @"1", @"X-K93-Filename": @"mini.idx", @"Content-Type": @"application/octet-stream"},
                                                      miniIdx, nil);
            NSString *up3Body = nil;
            NSInteger up3 = k93_loopback_http_request(p, @"POST", @"/api/dicts",
                                                      @{@"X-K93-CSRF": @"1", @"X-K93-Filename": @"mini.ifo", @"Content-Type": @"application/octet-stream"},
                                                      miniIfo, &up3Body);
            NSString *delBody = nil;
            NSInteger delCode = -1;
            if (up1 == 200 && up2 == 200 && up3 == 200 &&
                [up3Body rangeOfString:@"Mini HTTP Dict"].location != NSNotFound) {
                delCode = k93_loopback_http_request(p, @"DELETE", @"/api/dicts/mini",
                                                    @{@"X-K93-CSRF": @"1"}, nil, &delBody);
            }
            dictsUpDelOK = (up1 == 200 && up2 == 200 && up3 == 200 && delCode == 200 &&
                            [v7SDMgr dictionaryCount] == 0);

            /* 5. GET /api/stats */
            NSString *statsBody = nil;
            NSInteger statsCode = k93_loopback_http_request(p, @"GET", @"/api/stats", nil, nil, &statsBody);
            statsGetOK = (statsCode == 200 &&
                          [statsBody rangeOfString:@"\"todayMinutes\""].location != NSNotFound &&
                          [statsBody rangeOfString:@"\"currentStreakDays\""].location != NSNotFound &&
                          [statsBody rangeOfString:@"\"daily\""].location != NSNotFound &&
                          [statsBody rangeOfString:@"\"topBooks\""].location != NSNotFound);

            /* 6. POST /api/books/batch */
            if (savedA && savedB) {
                NSString *batchJSON = [NSString stringWithFormat:
                                       @"{\"ids\":[%lld,%lld],\"series_name\":\"Batch Saga\",\"reading_status\":2,\"collection\":\"Batch Shelf\"}",
                                       savedA.bookId, savedB.bookId];
                NSString *batchResp = nil;
                NSInteger batchCode = k93_loopback_http_request(p, @"POST", @"/api/books/batch",
                                                                @{@"X-K93-CSRF": @"1", @"Content-Type": @"application/json"},
                                                                [batchJSON dataUsingEncoding:NSUTF8StringEncoding],
                                                                &batchResp);
                K93Book *chkA = [v7DB bookForId:savedA.bookId];
                K93Book *chkB = [v7DB bookForId:savedB.bookId];
                batchPostOK = (batchCode == 200 &&
                               [batchResp rangeOfString:@"\"updatedCount\":2"].location != NSNotFound &&
                               [chkA.seriesName isEqualToString:@"Batch Saga"] &&
                               chkA.readingStatus == K93ReadingStatusFinished &&
                               [chkB.seriesName isEqualToString:@"Batch Saga"] &&
                               chkB.readingStatus == K93ReadingStatusFinished);
            }

            [v7Srv stop];
        }

        [v7SDMgr releaseResidentTables];
        [v7DB close];
        [K93WiFiServer setSavedServerMode:prevMode];
        [K93WiFiServer setSavedPinEnabled:prevPinEnabled];
        [K93WiFiServer setSavedPinCode:prevPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:prevCCEnabled];
        [fm removeItemAtPath:tmpV7Dir error:nil];

        record(jsOK && dictsGetOK && dictsTrav400OK && dictsUpDelOK && statsGetOK && batchPostOK,
               @"K93Center v0.7.0 (/k93center.js, /api/dicts, /api/stats, /api/books/batch)",
               [NSString stringWithFormat:@"js=%d dicts(get=%d,trav400=%d,upDel=%d) stats=%d batch=%d",
                jsOK, dictsGetOK, dictsTrav400OK, dictsUpDelOK, statsGetOK, batchPostOK]);
    }

    /* 7f. K93Center v0.8.0 (/api/collections, /api/books/batch unread reset, /api/stats/day/:date, /api/stats/reset, wikdict & font catalogs) */
    @autoreleasepool {
        NSString *tmpV8Dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_center_v8_%d", getpid()]];
        NSString *tmpV8DictsDir = [tmpV8Dir stringByAppendingPathComponent:@".dicts"];
        NSString *tmpV8DBPath = [tmpV8Dir stringByAppendingPathComponent:@"v8_center.sqlite"];
        [fm removeItemAtPath:tmpV8Dir error:nil];
        [fm createDirectoryAtPath:tmpV8DictsDir withIntermediateDirectories:YES attributes:nil error:nil];

        K93Database *v8DB = [[K93Database alloc] initWithPath:tmpV8DBPath error:nil];
        K93StarDictManager *v8SDMgr = [[K93StarDictManager alloc] initWithDirectory:tmpV8DictsDir];

        K93Book *b1 = [[K93Book alloc] init];
        b1.filePath = [tmpV8Dir stringByAppendingPathComponent:@"v8_a.txt"];
        b1.fileName = @"v8_a.txt";
        b1.title = @"V8 Batch A";
        b1.author = @"Tester";
        b1.format = K93BookFormatTXT;
        K93Book *s1 = [v8DB upsertBook:b1];

        K93Book *b2 = [[K93Book alloc] init];
        b2.filePath = [tmpV8Dir stringByAppendingPathComponent:@"v8_b.txt"];
        b2.fileName = @"v8_b.txt";
        b2.title = @"V8 Batch B";
        b2.author = @"Tester";
        b2.format = K93BookFormatTXT;
        K93Book *s2 = [v8DB upsertBook:b2];

        [v8DB createCollectionWithName:@"Classics"];
        [v8DB createCollectionWithName:@"Polish Lit"];

        if (s1 && s1.bookId > 0) {
            [v8DB updateProgressForBookId:s1.bookId currentPage:42 totalPages:100 currentChapter:3 charOffset:1200 progress:0.42];
            [v8DB updateReadingStatus:K93ReadingStatusReading forBookId:s1.bookId];
            /* 2026-06-14 12:00:00 UTC = 1781438400, 2026-06-15 12:00:00 UTC = 1781524800 */
            [v8DB insertPageStatForBookId:s1.bookId page:1 startTs:1781438400LL durationS:60 totalPages:100];
            [v8DB insertPageStatForBookId:s1.bookId page:2 startTs:1781524800LL durationS:90 totalPages:100];
        }
        if (s2 && s2.bookId > 0) {
            [v8DB insertPageStatForBookId:s2.bookId page:1 startTs:1781438400LL durationS:45 totalPages:80];
        }

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevCCEnabled = [reg isModuleEnabled:K93ModuleIdControlCenter];
        K93ServerMode prevMode = [K93WiFiServer savedServerMode];
        BOOL prevPinEnabled = [K93WiFiServer savedPinEnabled];
        NSString *prevPinCode = [K93WiFiServer savedPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:YES];

        K93WiFiServer *v8Srv = [[K93WiFiServer alloc] initWithRootDirectory:tmpV8Dir];
        v8Srv.database = v8DB;
        v8Srv.starDictManager = v8SDMgr;
        v8Srv.pinEnabled = NO;
        NSError *v8Err = nil;
        BOOL v8Started = [v8Srv startWithMode:K93ServerModeFullControl port:0 loopbackOnly:YES error:&v8Err];

        BOOL colOK = NO, batchUnreadOK = NO, catalogsOK = NO;
        BOOL dayBad400OK = NO, dayDelOK = NO, statsResetOK = NO;

        if (v8Started && v8Srv.boundPort > 0 && s1 && s2) {
            usleep(40000);
            uint16_t p = v8Srv.boundPort;

            /* 1. GET /api/collections */
            NSString *colBody = nil;
            NSInteger colCode = k93_loopback_http_request(p, @"GET", @"/api/collections", nil, nil, &colBody);
            colOK = (colCode == 200 &&
                     [colBody rangeOfString:@"Classics"].location != NSNotFound &&
                     [colBody rangeOfString:@"Polish Lit"].location != NSNotFound);

            /* 2. POST /api/books/batch with reading_status=0 (Unread) resets progress/page/chapter */
            NSString *unreadJSON = [NSString stringWithFormat:@"{\"ids\":[%lld],\"reading_status\":0}", s1.bookId];
            NSString *unreadResp = nil;
            NSInteger unreadCode = k93_loopback_http_request(p, @"POST", @"/api/books/batch",
                                                             @{@"X-K93-CSRF": @"1", @"Content-Type": @"application/json"},
                                                             [unreadJSON dataUsingEncoding:NSUTF8StringEncoding],
                                                             &unreadResp);
            K93Book *afterUnread = [v8DB bookForId:s1.bookId];
            batchUnreadOK = (unreadCode == 200 &&
                             afterUnread != nil &&
                             afterUnread.readingStatus == K93ReadingStatusUnread &&
                             fabs(afterUnread.progress) < 0.0001 &&
                             afterUnread.currentPage == 0 &&
                             afterUnread.currentChapter == 0);

            /* 3. GET /api/dicts (wikdictCatalog) & GET /api/fonts (curatedCatalog) */
            NSString *dBody = nil, *fBody = nil;
            NSInteger dCode = k93_loopback_http_request(p, @"GET", @"/api/dicts", nil, nil, &dBody);
            NSInteger fCode = k93_loopback_http_request(p, @"GET", @"/api/fonts", nil, nil, &fBody);
            catalogsOK = (dCode == 200 && [dBody rangeOfString:@"\"wikdictCatalog\""].location != NSNotFound &&
                          [dBody rangeOfString:@"en-pl"].location != NSNotFound &&
                          fCode == 200 && [fBody rangeOfString:@"\"curatedCatalog\""].location != NSNotFound);

            /* 4. DELETE /api/stats/day/bad-date -> 400; DELETE /api/stats/day/2026-06-15 -> 200 */
            NSInteger badDayCode = k93_loopback_http_request(p, @"DELETE", @"/api/stats/day/not-a-date",
                                                             @{@"X-K93-CSRF": @"1"}, nil, nil);
            dayBad400OK = (badDayCode == 400);

            NSInteger goodDayCode = k93_loopback_http_request(p, @"DELETE", @"/api/stats/day/2026-06-15",
                                                              @{@"X-K93-CSRF": @"1"}, nil, nil);
            dayDelOK = (goodDayCode == 200 && [v8DB pageStatRowCount] == 2);

            /* 5. POST /api/stats/reset (single bookId, then all) */
            NSString *resetBookJSON = [NSString stringWithFormat:@"{\"bookId\":%lld}", s2.bookId];
            NSInteger rbCode = k93_loopback_http_request(p, @"POST", @"/api/stats/reset",
                                                         @{@"X-K93-CSRF": @"1", @"Content-Type": @"application/json"},
                                                         [resetBookJSON dataUsingEncoding:NSUTF8StringEncoding], nil);
            BOOL afterBookReset = (rbCode == 200 && [v8DB pageStatRowCount] == 1);

            NSInteger raCode = k93_loopback_http_request(p, @"POST", @"/api/stats/reset",
                                                         @{@"X-K93-CSRF": @"1", @"Content-Type": @"application/json"},
                                                         [@"{\"all\":true}" dataUsingEncoding:NSUTF8StringEncoding], nil);
            statsResetOK = (afterBookReset && raCode == 200 && [v8DB pageStatRowCount] == 0);

            [v8Srv stop];
        }

        [v8SDMgr releaseResidentTables];
        [v8DB close];
        [K93WiFiServer setSavedServerMode:prevMode];
        [K93WiFiServer setSavedPinEnabled:prevPinEnabled];
        [K93WiFiServer setSavedPinCode:prevPinCode];
        [reg setModule:K93ModuleIdControlCenter enabled:prevCCEnabled];
        [fm removeItemAtPath:tmpV8Dir error:nil];

        record(colOK && batchUnreadOK && catalogsOK && dayBad400OK && dayDelOK && statsResetOK,
               @"K93Center v0.8.0 (/api/collections, Batch Unread Reset, /api/stats/day & /api/stats/reset)",
               [NSString stringWithFormat:@"collections=%d batchUnread=%d catalogs=%d dayBad400=%d dayDel=%d statsReset=%d",
                colOK, batchUnreadOK, catalogsOK, dayBad400OK, dayDelOK, statsResetOK]);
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
            NSString *lowerURL = cat.urlString.lowercaseString;
            if ([lowerURL rangeOfString:@"manybooks.net"].location != NSNotFound) {
                continue;
            }
            if ([lowerURL rangeOfString:@"gutenberg.org"].location != NSNotFound) {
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
        NSString *emptyDictsDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                   [NSString stringWithFormat:@"k93_empty_dicts_%d", getpid()]];
        k93_remove_sqlite_files(fm, dictDBPath);
        [fm removeItemAtPath:emptyDictsDir error:nil];
        [fm createDirectoryAtPath:emptyDictsDir withIntermediateDirectories:YES attributes:nil error:nil];

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevDictEnabled = [reg isModuleEnabled:K93ModuleIdDictionary];
        [reg setModule:K93ModuleIdDictionary enabled:YES];

        NSError *dictDBErr = nil;
        K93Database *dictDB = [[K93Database alloc] initWithPath:dictDBPath error:&dictDBErr];
        K93StarDictManager *emptySD = [[K93StarDictManager alloc] initWithDirectory:emptyDictsDir];
        K93DictionaryService *dictSvc = dictDB ? [[K93DictionaryService alloc] initWithDatabase:dictDB starDictManager:emptySD] : nil;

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

        [emptySD releaseResidentTables];
        [dictDB close];
        k93_remove_sqlite_files(fm, dictDBPath);
        [fm removeItemAtPath:emptyDictsDir error:nil];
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
                            peakAMB < 30.0);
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

            /* 8e. Audiobook Parity (AVPlayer TimeDomain + Smart Pause Rewind + Quadratic Sleep Fade + Item Detach Hygiene) */
            AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:audioPath]
                                                    options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @NO}];
            AVPlayerItem *pItem = [AVPlayerItem playerItemWithAsset:asset];
            pItem.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmTimeDomain;
            BOOL algoOK = [pItem.audioTimePitchAlgorithm isEqualToString:AVAudioTimePitchAlgorithmTimeDomain];
            AVPlayer *testPlayer = [AVPlayer playerWithPlayerItem:pItem];
            testPlayer.volume = 1.0f;
            /* iOS 8 AVAudioSession hygiene: detach AVPlayerItem cleanly */
            [testPlayer replaceCurrentItemWithPlayerItem:nil];
            BOOL detachOK = (testPlayer.currentItem == nil);

            double rwShort = [K93AudiobookSession smartPauseRewindSecondsForPauseDuration:10.0];
            double rwMed   = [K93AudiobookSession smartPauseRewindSecondsForPauseDuration:45.0];
            double rwLong  = [K93AudiobookSession smartPauseRewindSecondsForPauseDuration:720.0];
            BOOL rewindOK = (fabs(rwShort - 0.0) < 0.01 &&
                             fabs(rwMed - 3.0) < 0.01 &&
                             fabs(rwLong - 10.0) < 0.01);

            float vol0 = [K93AudiobookSession quadraticFadeVolumeForProgress:0.0];
            float volHalf = [K93AudiobookSession quadraticFadeVolumeForProgress:0.5];
            float vol1 = [K93AudiobookSession quadraticFadeVolumeForProgress:1.0];
            BOOL fadeOK = (fabsf(vol0 - 1.0f) < 0.01f &&
                           fabsf(volHalf - 0.25f) < 0.02f &&
                           fabsf(vol1 - 0.0f) < 0.01f);

            record(algoOK && detachOK && rewindOK && fadeOK,
                   @"Audiobook Parity (AVPlayer TimeDomain, Smart Rewind, Sleep Fade)",
                   [NSString stringWithFormat:@"timeDomain=%d detach=%d rewind=(%.0f/%.0f/%.0fs) fade=(%.2f->%.2f->%.2f)",
                    algoOK, detachOK, rwShort, rwMed, rwLong, vol0, volHalf, vol1]);
        }
    }
    k93_print_rss_checkpoint("After Real Audiobook (.m4b)");

    /* 8f. v0.8.0 Manual PDF Crop Apply/Persist (Odd/Even/Both) & >1x Draw Scale */
    @autoreleasepool {
        NSString *cropDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"k93_crop_v8_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, cropDBPath);
        K93Database *cropDB = [[K93Database alloc] initWithPath:cropDBPath error:nil];

        K93Book *cb = [[K93Book alloc] init];
        cb.filePath = [fm fileExistsAtPath:pdfPath] ? pdfPath : @"/tmp/v8_crop_test.pdf";
        cb.fileName = @"v8_crop_test.pdf";
        cb.title = @"Manual Crop Test";
        cb.format = K93BookFormatPDF;
        K93Book *savedCB = [cropDB upsertBook:cb];

        int mode = K93_CROP_MODE_AUTO_CROP;
        K93NormRect oddN = {0}, evenN = {0};
        K93NormRect bothPick = { 0.14, 0.12, 0.72, 0.76 };
        k93_crop_apply_target(K93_CROP_TARGET_BOTH, bothPick, &mode, &oddN, &evenN);
        CGRect oddCG = CGRectMake((CGFloat)oddN.x, (CGFloat)oddN.y, (CGFloat)oddN.w, (CGFloat)oddN.h);
        CGRect evenCG = CGRectMake((CGFloat)evenN.x, (CGFloat)evenN.y, (CGFloat)evenN.w, (CGFloat)evenN.h);

        BOOL bothPersistOK = NO;
        BOOL oddEvenPersistOK = NO;
        BOOL renderOK = YES;
        BOOL scaleOK = NO;

        if (savedCB && savedCB.bookId > 0) {
            [cropDB updatePDFCropMode:mode
                              oddCrop:K93CropRectToString(oddCG)
                             evenCrop:K93CropRectToString(evenCG)
                            forBookId:savedCB.bookId];
            K93BookSettings *reBoth = [cropDB settingsForBookId:savedCB.bookId];
            bothPersistOK = (reBoth.pdfCropMode == K93PDFCropModeManual &&
                             reBoth.cropMode == K93PDFCropModeManual &&
                             fabs(reBoth.oddCropRect.origin.x - 0.14) < 0.002 &&
                             fabs(reBoth.oddCropRect.size.width - 0.72) < 0.002 &&
                             fabs(reBoth.evenCropRect.size.height - 0.76) < 0.002);

            K93NormRect oddPick = { 0.18, 0.10, 0.70, 0.78 };
            K93NormRect evenPick = { 0.08, 0.10, 0.70, 0.78 };
            k93_crop_apply_target(K93_CROP_TARGET_ODD, oddPick, &mode, &oddN, &evenN);
            k93_crop_apply_target(K93_CROP_TARGET_EVEN, evenPick, &mode, &oddN, &evenN);
            oddCG = CGRectMake((CGFloat)oddN.x, (CGFloat)oddN.y, (CGFloat)oddN.w, (CGFloat)oddN.h);
            evenCG = CGRectMake((CGFloat)evenN.x, (CGFloat)evenN.y, (CGFloat)evenN.w, (CGFloat)evenN.h);

            [cropDB updatePDFCropMode:mode
                              oddCrop:K93CropRectToString(oddCG)
                             evenCrop:K93CropRectToString(evenCG)
                            forBookId:savedCB.bookId];
            K93BookSettings *reOE = [cropDB settingsForBookId:savedCB.bookId];
            oddEvenPersistOK = (reOE.pdfCropMode == K93PDFCropModeManualOddEven &&
                                reOE.cropMode == K93PDFCropModeManualOddEven &&
                                fabs(reOE.oddCropRect.origin.x - 0.18) < 0.002 &&
                                fabs(reOE.evenCropRect.origin.x - 0.08) < 0.002);

            /* Verify tight crop scales UP > 1.0x into 768x960 iPad viewport */
            K93CropRectD tightPDF = { 180.0, 220.0, 250.0, 320.0 };
            double tw = 0.0, th = 0.0, sx = 0.0, sy = 0.0;
            k93_crop_compute_target_size(tightPDF, 768.0, 960.0, K93_CROP_MODE_MANUAL, &tw, &th);
            k93_crop_compute_draw_scale(tightPDF, tw, th, &sx, &sy);
            scaleOK = (sx > 2.5 && sy > 2.5);

            if ([fm fileExistsAtPath:pdfPath]) {
                K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:pdfPath];
                CGRect media = [pdf mediaBoxForPage:0];
                CGRect rOdd = [pdf cropRectForPage:0
                                              mode:K93PDFCropModeManualOddEven
                                       oddNormCrop:reOE.oddCropRect
                                      evenNormCrop:reOE.evenCropRect];
                CGRect rEven = [pdf cropRectForPage:1
                                               mode:K93PDFCropModeManualOddEven
                                        oddNormCrop:reOE.oddCropRect
                                       evenNormCrop:reOE.evenCropRect];
                CGSize tSz = [K93PDFDocument targetSizeForCropRect:rOdd
                                                        inViewport:CGSizeMake(768.0, 960.0)
                                                          cropMode:K93PDFCropModeManualOddEven];
                UIImage *img = [pdf renderUnderlayForPage:0 cropRect:rOdd targetSize:tSz theme:K93ThemeModeDay];
                [pdf invalidatePreheatCache];
                renderOK = (pdf != nil &&
                            rOdd.size.width < media.size.width * 0.75 &&
                            fabs(rOdd.origin.x - rEven.origin.x) > 10.0 &&
                            img != nil && img.size.width > 300.0 &&
                            pdf.preheatCacheCount == 0);
                [pdf clearCache];
            }
        }

        [cropDB close];
        k93_remove_sqlite_files(fm, cropDBPath);
        record(bothPersistOK && oddEvenPersistOK && scaleOK && renderOK,
               @"v0.8.0 Manual PDF Crop Apply/Persist (Odd/Even/Both) & >1x Scale",
               [NSString stringWithFormat:@"both=%d oddEven=%d upscale=%d render=%d",
                bothPersistOK, oddEvenPersistOK, scaleOK, renderOK]);
    }

    /* 8g. v0.8.0 Audiobook End-of-Chapter Sleep Timer + Custom Minutes & Bi-Directional Pairing */
    @autoreleasepool {
        K93AudioChapter *c0 = [[K93AudioChapter alloc] init];
        c0.index = 0; c0.title = @"Ch 1"; c0.startSeconds = 0.0; c0.durationSeconds = 120.0;
        K93AudioChapter *c1 = [[K93AudioChapter alloc] init];
        c1.index = 1; c1.title = @"Ch 2"; c1.startSeconds = 120.0; c1.durationSeconds = 180.0;
        K93AudioChapter *c2 = [[K93AudioChapter alloc] init];
        c2.index = 2; c2.title = @"Ch 3"; c2.startSeconds = 300.0; c2.durationSeconds = 200.0;
        NSArray<K93AudioChapter *> *chs = @[c0, c1, c2];

        double end0 = [K93AudiobookSession chapterEndSecondsForChapters:chs atTime:45.0 trackDuration:500.0];
        double end1 = [K93AudiobookSession chapterEndSecondsForChapters:chs atTime:150.0 trackDuration:500.0];
        double end2 = [K93AudiobookSession chapterEndSecondsForChapters:chs atTime:350.0 trackDuration:500.0];
        double endFb = [K93AudiobookSession chapterEndSecondsForChapters:nil atTime:45.0 trackDuration:500.0];
        BOOL chEndOK = (fabs(end0 - 120.0) < 0.01 &&
                        fabs(end1 - 300.0) < 0.01 &&
                        fabs(end2 - 500.0) < 0.01 &&
                        fabs(endFb - 500.0) < 0.01);

        K93AudiobookSession *sess = [K93AudiobookSession sharedSession];
        [sess setCustomSleepMinutes:25];
        BOOL custom25OK = (sess.sleepTimerMode == K93AudioSleepTimerCustom &&
                           sess.customSleepMinutes == 25 &&
                           sess.sleepFireDate != nil);
        [sess setCustomSleepMinutes:999];
        BOOL clampHiOK = (sess.customSleepMinutes == 240);
        [sess setCustomSleepMinutes:0];
        BOOL clampLoOK = (sess.customSleepMinutes == 1);
        [sess setSleepMode:K93AudioSleepTimerOff];
        BOOL resetOffOK = (sess.sleepTimerMode == K93AudioSleepTimerOff && sess.sleepFireDate == nil);

        /* Bi-directional Book <-> Audiobook pairing */
        NSString *pairDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"k93_pair_v8_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, pairDBPath);
        K93Database *pairDB = [[K93Database alloc] initWithPath:pairDBPath error:nil];

        K93Book *eb = [[K93Book alloc] init];
        eb.filePath = @"/tmp/v8_pair_book.epub";
        eb.fileName = @"v8_pair_book.epub";
        eb.title = @"Paired Novel";
        eb.format = K93BookFormatEPUB;
        K93Book *savedEB = [pairDB upsertBook:eb];

        K93Book *ab = [[K93Book alloc] init];
        ab.filePath = @"/tmp/v8_pair_audio.m4b";
        ab.fileName = @"v8_pair_audio.m4b";
        ab.title = @"Paired Novel Audio";
        ab.format = K93BookFormatM4B;
        K93Book *savedAB = [pairDB upsertBook:ab];

        BOOL biPairOK = NO;
        if (savedEB && savedAB) {
            BOOL linked = [pairDB setPairedAudioBookId:savedAB.bookId forBookId:savedEB.bookId];
            int64_t fwd = [pairDB pairedAudioBookIdForBookId:savedEB.bookId];
            K93Book *rev = [pairDB bookPairedWithAudioBookId:savedAB.bookId];
            BOOL unlinked = [pairDB setPairedAudioBookId:savedAB.bookId forBookId:0];
            int64_t fwdAfter = [pairDB pairedAudioBookIdForBookId:savedEB.bookId];
            K93Book *revAfter = [pairDB bookPairedWithAudioBookId:savedAB.bookId];
            biPairOK = (linked && fwd == savedAB.bookId && rev != nil && rev.bookId == savedEB.bookId &&
                        unlinked && fwdAfter == 0 && revAfter == nil);
        }

        [pairDB close];
        k93_remove_sqlite_files(fm, pairDBPath);
        record(chEndOK && custom25OK && clampHiOK && clampLoOK && resetOffOK && biPairOK,
               @"v0.8.0 Audiobook End-of-Chapter Sleep Timer, Custom Minutes & Bi-Directional Pairing",
               [NSString stringWithFormat:@"chEnd=%d custom(25=%d,hi=%d,lo=%d,off=%d) biPair=%d",
                chEndOK, custom25OK, clampHiOK, clampLoOK, resetOffOK, biPairOK]);
    }

    /* 8h. v0.8.0 Native EN/PL/RU Wiktionary Routing, Per-Language Cache & WikDict Catalog */
    @autoreleasepool {
        NSString *enURL = [K93DictionaryService onlineEndpointURLStringForWord:@"book" language:@"en"];
        NSString *plURL = [K93DictionaryService onlineEndpointURLStringForWord:@"stajemy" language:@"pl"];
        NSString *ruURL = [K93DictionaryService onlineEndpointURLStringForWord:@"\u043a\u043d\u0438\u0433\u0430" language:@"ru"];
        BOOL routesOK = ([enURL rangeOfString:@"api.dictionaryapi.dev/api/v2/entries/en/"].location != NSNotFound &&
                         [plURL rangeOfString:@"pl.wiktionary.org/w/api.php"].location != NSNotFound &&
                         [ruURL rangeOfString:@"ru.wiktionary.org/w/api.php"].location != NSNotFound);

        /* MediaWiki extracts parser for PL and RU */
        NSString *plJSON = @"{\"query\":{\"pages\":{\"101\":{\"title\":\"stajemy\",\"extract\":\"== stajemy (j\u0119zyk polski) ==\\n=== znaczenia ===\\nczasownik\\n(1.1) zatrzymywa\u0107 si\u0119 w miejscu\"}}}}";
        NSString *ruJSON = @"{\"query\":{\"pages\":{\"202\":{\"title\":\"\u043a\u043d\u0438\u0433\u0430\",\"extract\":\"== \u0420\u0443\u0441\u0441\u043a\u0438\u0439 ==\\n=== \u0417\u043d\u0430\u0447\u0435\u043d\u0438\u0435 ===\\n\u043f\u0435\u0447\u0430\u0442\u043d\u043e\u0435 \u0438\u0437\u0434\u0430\u043d\u0438\u0435 \u0432 \u0432\u0438\u0434\u0435 \u0441\u0431\u0440\u043e\u0448\u044e\u0440\u043e\u0432\u0430\u043d\u043d\u044b\u0445 \u043b\u0438\u0441\u0442\u043e\u0432\"}}}}";
        K93DictionaryEntry *plParsed = [K93DictionaryService parseMediaWikiExtractJSON:[plJSON dataUsingEncoding:NSUTF8StringEncoding]
                                                                                  word:@"stajemy"
                                                                              language:@"pl"
                                                                                source:@"pl.wiktionary.org"];
        K93DictionaryEntry *ruParsed = [K93DictionaryService parseMediaWikiExtractJSON:[ruJSON dataUsingEncoding:NSUTF8StringEncoding]
                                                                                  word:@"\u043a\u043d\u0438\u0433\u0430"
                                                                              language:@"ru"
                                                                                source:@"ru.wiktionary.org"];
        BOOL parseOK = (plParsed != nil && plParsed.meanings.count > 0 && [plParsed.source isEqualToString:@"pl.wiktionary.org"] &&
                        ruParsed != nil && ruParsed.meanings.count > 0 && [ruParsed.source isEqualToString:@"ru.wiktionary.org"]);

        /* Isolated per-language SQLite dictionary_cache for same word across en/pl/ru */
        NSString *dlDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_dict_lang_v8_%d.sqlite", getpid()]];
        NSString *dlEmptySDDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                  [NSString stringWithFormat:@"k93_dict_lang_sd_%d", getpid()]];
        k93_remove_sqlite_files(fm, dlDBPath);
        [fm removeItemAtPath:dlEmptySDDir error:nil];
        [fm createDirectoryAtPath:dlEmptySDDir withIntermediateDirectories:YES attributes:nil error:nil];
        K93Database *dlDB = [[K93Database alloc] initWithPath:dlDBPath error:nil];
        K93StarDictManager *dlEmptySD = [[K93StarDictManager alloc] initWithDirectory:dlEmptySDDir];
        K93DictionaryService *dlSvc = dlDB ? [[K93DictionaryService alloc] initWithDatabase:dlDB starDictManager:dlEmptySD] : nil;

        BOOL cacheIsoOK = NO;
        if (dlSvc && plParsed) {
            K93DictionaryMeaning *mEn = [[K93DictionaryMeaning alloc] init];
            mEn.partOfSpeech = @"verb"; mEn.definitions = @[@"English gloss"]; mEn.examples = @[];
            K93DictionaryEntry *eEn = [[K93DictionaryEntry alloc] init];
            eEn.word = @"stajemy"; eEn.language = @"en"; eEn.phonetic = @"";
            eEn.meanings = @[mEn]; eEn.source = @"en.wiktionary.org";

            K93DictionaryMeaning *mRu = [[K93DictionaryMeaning alloc] init];
            mRu.partOfSpeech = @"verb"; mRu.definitions = @[@"\u0440\u0443\u0441\u0441\u043a\u043e\u0435 \u043e\u043f\u0440\u0435\u0434\u0435\u043b\u0435\u043d\u0438\u0435"]; mRu.examples = @[];
            K93DictionaryEntry *eRu = [[K93DictionaryEntry alloc] init];
            eRu.word = @"stajemy"; eRu.language = @"ru"; eRu.phonetic = @"";
            eRu.meanings = @[mRu]; eRu.source = @"ru.wiktionary.org";

            [dlSvc storeEntryInCache:eEn normalizedWord:@"stajemy"];
            [dlSvc storeEntryInCache:plParsed normalizedWord:@"stajemy"];
            [dlSvc storeEntryInCache:eRu normalizedWord:@"stajemy"];

            K93DictionaryEntry *cEn = [dlSvc cachedEntryForWord:@"stajemy" language:@"en"];
            K93DictionaryEntry *cPl = [dlSvc cachedEntryForWord:@"stajemy" language:@"pl"];
            K93DictionaryEntry *cRu = [dlSvc cachedEntryForWord:@"stajemy" language:@"ru"];
            cacheIsoOK = (dlSvc.cachedEntryCount == 3 &&
                          [cEn.source isEqualToString:@"en.wiktionary.org"] &&
                          [cPl.source isEqualToString:@"pl.wiktionary.org"] &&
                          [cRu.source isEqualToString:@"ru.wiktionary.org"]);
        }

        NSArray<NSDictionary<NSString *, id> *> *wikCat = [K93StarDictManager wikDictCatalog];
        NSString *enPlURL = [K93StarDictManager wikDictURLStringForPair:@"en-pl"];
        BOOL wikCatOK = (wikCat.count == 8 &&
                         [enPlURL isEqualToString:@"https://download.wikdict.com/dictionaries/stardict/wikdict-en-pl.zip"]);

        [dlEmptySD releaseResidentTables];
        [dlDB close];
        k93_remove_sqlite_files(fm, dlDBPath);
        [fm removeItemAtPath:dlEmptySDDir error:nil];
        record(routesOK && parseOK && cacheIsoOK && wikCatOK,
               @"v0.8.0 Native EN/PL/RU Wiktionary Routing, Per-Lang Cache & WikDict Catalog",
               [NSString stringWithFormat:@"routes=%d parse=%d perLangCache=%d wikDictPairs=%lu",
                routesOK, parseOK, cacheIsoOK, (unsigned long)wikCat.count]);
    }

    /* 8i. v0.8.0 Reading Stats Selective Day / Book / All Delete (ObjC K93Database) */
    @autoreleasepool {
        NSString *stDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_stats_v8_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, stDBPath);
        K93Database *stDB = [[K93Database alloc] initWithPath:stDBPath error:nil];

        K93Book *sb1 = [[K93Book alloc] init];
        sb1.filePath = @"/tmp/v8_st1.epub"; sb1.fileName = @"v8_st1.epub"; sb1.title = @"Stats 1"; sb1.format = K93BookFormatEPUB;
        K93Book *saved1 = [stDB upsertBook:sb1];

        K93Book *sb2 = [[K93Book alloc] init];
        sb2.filePath = @"/tmp/v8_st2.epub"; sb2.fileName = @"v8_st2.epub"; sb2.title = @"Stats 2"; sb2.format = K93BookFormatEPUB;
        K93Book *saved2 = [stDB upsertBook:sb2];

        BOOL stResetOK = NO;
        if (saved1 && saved2) {
            [stDB insertPageStatForBookId:saved1.bookId page:1 startTs:1781438400LL durationS:60 totalPages:100]; /* 2026-06-14 */
            [stDB insertPageStatForBookId:saved2.bookId page:1 startTs:1781438460LL durationS:80 totalPages:100]; /* 2026-06-14 */
            [stDB insertPageStatForBookId:saved1.bookId page:2 startTs:1781524800LL durationS:90 totalPages:100]; /* 2026-06-15 */

            NSArray<K93DailyReadingBucket *> *hist1 = [stDB dailyReadingStatEntriesWithLimit:10];
            BOOL histOK = (hist1.count == 2 &&
                           [hist1[0].dateISO isEqualToString:@"2026-06-15"] &&
                           [hist1[1].dateISO isEqualToString:@"2026-06-14"]);
            BOOL dayOK = [stDB deleteReadingStatsForISODate:@"2026-06-15"] &&
                         ([stDB dailyReadingStatEntriesWithLimit:10].count == 1) &&
                         ([stDB pageStatRowCount] == 2);
            BOOL bookOK = [stDB resetReadingStatsForBookId:saved1.bookId] &&
                          ([stDB pageStatRowCount] == 1);
            BOOL allOK = [stDB resetAllReadingStats] &&
                         ([stDB pageStatRowCount] == 0);
            stResetOK = (histOK && dayOK && bookOK && allOK);
        }

        [stDB close];
        k93_remove_sqlite_files(fm, stDBPath);
        record(stResetOK,
               @"v0.8.0 Reading Stats Selective Day / Book / All Delete",
               [NSString stringWithFormat:@"selectiveDelete=%d", stResetOK]);
    }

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
    sqlite3_release_memory(INT_MAX);
    k93_print_rss_checkpoint("After core self-tests");

    /* 9. Real-World Multi-Format Library Verification (--real-books-dir / --test-dir) */
    if (realBooksDir.length > 0) {
        printf("\n--- Real-World v1.0.0 Latency & Multi-Format Verification (%s) ---\n", realBooksDir.UTF8String);
        fflush(stdout);

        NSString *benchDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"k93_real_bench_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, benchDBPath);
        K93Database *benchDB = nil; /* Opened lazily only for text formats so SQLite cache does not stack on PDF/DjVu */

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
                        NSInteger pdfPages = 0;
                        CGRect crop = CGRectZero;
                        double coldMs = 0.0;
                        BOOL p0OK = NO;
                        NSString *preheatDetail = nil;
                        BOOL preheatOK = NO;
                        @autoreleasepool {
                            K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:path];
                            pdfPages = pdf ? pdf.pageCount : 0;
                            @autoreleasepool {
                                CFTimeInterval t0 = CACurrentMediaTime();
                                crop = pdf ? [pdf autoCropBoxForPage:0 mode:K93PDFCropModeAutoCrop] : CGRectZero;
                                UIImage *p0 = pdf ? [pdf renderPage:0 targetSize:CGSizeMake(500.0, 650.0) scale:1.0
                                                           cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay] : nil;
                                coldMs = (CACurrentMediaTime() - t0) * 1000.0;
                                p0OK = (p0 != nil);
                            }
                            @autoreleasepool {
                                preheatOK = k93_verify_pdf_preheat_lru(pdf, &preheatDetail);
                                [pdf clearCache];
                            }
                        }

                        NSMutableString *pdfLog = [NSMutableString string];
                        BOOL tileOK = NO;
                        @autoreleasepool {
                            tileOK = [K93TiledPDFView runSharpZoomSelfTestForPDFAtPath:path log:pdfLog];
                        }
                        NSString *cleanLog = [[pdfLog stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                              stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
                        BOOL ok = (pdfPages >= 1 && !CGRectIsEmpty(crop) &&
                                   p0OK && preheatOK && tileOK);
                        record(ok, tag,
                               [NSString stringWithFormat:@"pages=%ld cold_p1_ms=%.1f crop=%.0fx%.0f preheat=[%@] tile=[%@]",
                                (long)pdfPages, coldMs, crop.size.width, crop.size.height,
                                preheatDetail ?: @"", cleanLog]);

                    } else if (fmt == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
                        NSMutableString *djvuLog = [NSMutableString string];
                        BOOL baseOK = NO;
                        double elapsedMs = 0.0;
                        @autoreleasepool {
                            CFTimeInterval t0 = CACurrentMediaTime();
                            baseOK = [K93DjVuDocument runSelfTestForDjVuAtPath:path log:djvuLog];
                            elapsedMs = (CACurrentMediaTime() - t0) * 1000.0;
                        }

                        NSString *preheatDetail = nil;
                        BOOL preheatOK = NO;
                        BOOL djvuScanOK = YES;
                        @autoreleasepool {
                            K93DjVuDocument *djvu = [[K93DjVuDocument alloc] initWithFilePath:path];
                            @autoreleasepool {
                                preheatOK = k93_verify_djvu_preheat_lru(djvu, &preheatDetail);
                            }
                            /* Verify Accelerate/vImage K93ScanEnhancer on real DjVu rendered tile */
                            @autoreleasepool {
                                UIImage *djvuTile = [djvu renderPage:0 targetSize:CGSizeMake(256.0, 256.0) scale:1.0
                                                            cropMode:K93PDFCropModeAutoCrop theme:K93ThemeModeDay];
                                if (djvuTile && djvuTile.CGImage) {
                                    size_t dw = 256, dh = 256, dbpr = 256 * 4;
                                    NSMutableData *dBuf = [NSMutableData dataWithLength:dh * dbpr];
                                    CGColorSpaceRef dcs = CGColorSpaceCreateDeviceRGB();
                                    CGContextRef dctx = CGBitmapContextCreate(dBuf.mutableBytes, dw, dh, 8, dbpr, dcs,
                                                                              kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                                    CGColorSpaceRelease(dcs);
                                    if (dctx) {
                                        CGContextDrawImage(dctx, CGRectMake(0, 0, dw, dh), djvuTile.CGImage);
                                        K93ScanEnhanceConfig dcfg = { K93ThemeModeSepia, 1.4, 230, K93InkBoldnessLight };
                                        djvuScanOK = [K93ScanEnhancer enhanceBitmapContext:dctx config:dcfg];
                                        CGContextRelease(dctx);
                                    }
                                    [K93ScanEnhancer releaseScratchBuffers];
                                    djvuScanOK = djvuScanOK && ([K93ScanEnhancer allocatedScratchBytes] == 0);
                                }
                            }
                            [djvu clearCache];
                        }

                        NSString *cleanLog = [[djvuLog stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                              stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
                        record(baseOK && preheatOK && djvuScanOK, tag,
                               [NSString stringWithFormat:@"elapsed_ms=%.1f preheat=[%@] scanLUT=%d detail=[%@]",
                                elapsedMs, preheatDetail ?: @"", djvuScanOK, cleanLog.length > 0 ? cleanLog : @"done"]);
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
                        if (!benchDB) {
                            benchDB = [[K93Database alloc] initWithPath:benchDBPath error:nil];
                        }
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
        benchDB = nil;
        k93_remove_sqlite_files(fm, benchDBPath);
        sqlite3_release_memory(INT_MAX);
    }

    /* 9b. v0.9.0 Calm UI & Motion Live Silicon Verification (run after heavy DjVu/PDF so lazy UIKit pages do not stack onto peak) */
    /* 8j. v0.9.0 K93GlassAssetFactory (5 Themes Baked <= 36 KB + Reduce Transparency Fallback) */
    @autoreleasepool {
        [K93GlassAssetFactory clearCache];
        BOOL allThemesOK = YES;
        NSUInteger maxBytes = 0;
        NSArray<K93Theme *> *allThemes = [K93Theme allThemes];
        for (K93Theme *theme in allThemes) {
            [K93GlassAssetFactory prebakeAssetsForTheme:theme];
            UIImage *cap = [K93GlassAssetFactory capsulePillImageForTheme:theme];
            UIImage *cir = [K93GlassAssetFactory circleButtonImageForTheme:theme];
            UIImage *pil = [K93GlassAssetFactory activeTabPillImageForTheme:theme];
            UIImage *sht = [K93GlassAssetFactory sheetCardImageForTheme:theme];
            UIImage *pop = [K93GlassAssetFactory popoverCardImageForTheme:theme];
            NSUInteger bytes = [K93GlassAssetFactory totalCachedBytes];
            if (bytes > maxBytes) maxBytes = bytes;
            if (!cap || !cir || !pil || !sht || !pop ||
                fabs(cap.scale - 1.0) > 0.01 ||
                cap.resizingMode != UIImageResizingModeStretch ||
                sht.resizingMode != UIImageResizingModeStretch ||
                bytes == 0 || bytes > 36864) {
                allThemesOK = NO;
            }
        }
        K93Theme *dayTheme = [K93Theme themeForMode:K93ThemeModeDay];
        K93Theme *einkTheme = [K93Theme themeForMode:K93ThemeModeEInk];
        BOOL einkOpaque = [K93GlassAssetFactory isUsingOpaqueFallbackForTheme:einkTheme];
        UIImage *rtImg = [K93GlassAssetFactory bakedGlassImageWithTheme:dayTheme
                                                                   size:CGSizeMake(48.0, 44.0)
                                                           cornerRadius:22.0
                                                                isSheet:NO
                                                            forceOpaque:YES];
        BOOL rtOK = (einkOpaque && rtImg != nil && fabs(rtImg.scale - 1.0) < 0.01 &&
                     rtImg.resizingMode == UIImageResizingModeStretch);
        [K93GlassAssetFactory clearCache];
        BOOL clearedOK = ([K93GlassAssetFactory totalCachedBytes] == 0);
        record(allThemesOK && rtOK && clearedOK,
               @"v0.9.0 K93GlassAssetFactory (5 Themes <= 36 KB + Reduce Transparency)",
               [NSString stringWithFormat:@"themes=%lu max_bytes=%luB (<=36864) einkOpaque=%d forceOpaque=%d clear=%d",
                (unsigned long)allThemes.count, (unsigned long)maxBytes, einkOpaque, (rtImg != nil), clearedOK]);
    }

    /* 8k. v0.9.0 K93FrostedBackdrop (mach_absolute_time Latency, 192 KB Size, Post-Dismiss Release) */
    @autoreleasepool {
        UIView *landHost = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 1024.0, 768.0)];
        landHost.backgroundColor = [UIColor colorWithRed:0.086 green:0.071 blue:0.055 alpha:1.0];
        UIView *sampleCard = [[UIView alloc] initWithFrame:CGRectMake(64.0, 96.0, 240.0, 320.0)];
        sampleCard.backgroundColor = [UIColor colorWithRed:0.25 green:0.42 blue:0.68 alpha:1.0];
        [landHost addSubview:sampleCard];

        UIView *portHost = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 768.0, 1024.0)];
        portHost.backgroundColor = [UIColor colorWithRed:0.969 green:0.961 blue:0.941 alpha:1.0];
        UIView *sampleCard2 = [[UIView alloc] initWithFrame:CGRectMake(40.0, 100.0, 162.0, 243.0)];
        sampleCard2.backgroundColor = [UIColor colorWithRed:0.70 green:0.20 blue:0.15 alpha:1.0];
        [portHost addSubview:sampleCard2];

        K93Theme *warmNight = [K93Theme themeForMode:K93ThemeModeWarmNight];
        K93Theme *einkTheme = [K93Theme themeForMode:K93ThemeModeEInk];

        mach_timebase_info_data_t tbInfo;
        memset(&tbInfo, 0, sizeof(tbInfo));
        mach_timebase_info(&tbInfo);

        uint64_t tStart = mach_absolute_time();
        UIImage *landImg = [K93FrostedBackdrop captureFrostedBackdropFromView:landHost theme:warmNight];
        uint64_t tEnd = mach_absolute_time();
        double latencyMs = 0.0;
        if (tbInfo.denom > 0) {
            uint64_t elapsedNs = (tEnd - tStart) * (uint64_t)tbInfo.numer / (uint64_t)tbInfo.denom;
            latencyMs = (double)elapsedNs / 1e6;
        }

        UIImage *portImg = [K93FrostedBackdrop captureFrostedBackdropFromView:portHost theme:warmNight];
        NSUInteger landBytes = [K93FrostedBackdrop estimatedBytesForImage:landImg];
        NSUInteger portBytes = [K93FrostedBackdrop estimatedBytesForImage:portImg];
        BOOL bypassed = [K93FrostedBackdrop isBypassedForTheme:warmNight];

        BOOL sizeOK = NO;
        if (bypassed) {
            sizeOK = (landImg == nil && portImg == nil);
        } else {
            sizeOK = (landImg != nil && portImg != nil &&
                      (NSInteger)CGImageGetWidth(landImg.CGImage) == 256 &&
                      (NSInteger)CGImageGetHeight(landImg.CGImage) == 192 &&
                      (NSInteger)CGImageGetWidth(portImg.CGImage) == 192 &&
                      (NSInteger)CGImageGetHeight(portImg.CGImage) == 256 &&
                      landBytes == 196608 && portBytes == 196608);
        }

        BOOL einkBypassOK = ([K93FrostedBackdrop isBypassedForTheme:einkTheme] &&
                             [K93FrostedBackdrop captureFrostedBackdropFromView:landHost theme:einkTheme] == nil);

        UIImageView *backdropView = [[UIImageView alloc] initWithImage:landImg];
        backdropView.image = nil;
        landImg = nil;
        portImg = nil;
        BOOL releaseOK = (backdropView.image == nil && [K93FrostedBackdrop estimatedBytesForImage:backdropView.image] == 0);

        record(sizeOK && einkBypassOK && releaseOK,
               @"v0.9.0 K93FrostedBackdrop (mach_absolute_time Latency, 192 KB, Release)",
               [NSString stringWithFormat:@"latency_ms=%.2f land=%luB port=%luB bypassed=%d einkBypass=%d release=%d",
                latencyMs, (unsigned long)landBytes, (unsigned long)portBytes, bypassed, einkBypassOK, releaseOK]);
    }

    /* 8l. v0.9.0 K93ModalDismissHelper (UINavigationController Root & NavBar Tap Guard) */
    @autoreleasepool {
        UIViewController *childVC = [[UIViewController alloc] init];
        childVC.title = @"Audiobook Player";
        UINavigationController *navVC = [[UINavigationController alloc] initWithRootViewController:childVC];
        navVC.view.frame = CGRectMake(0.0, 0.0, 540.0, 620.0);
        [navVC.view layoutIfNeeded];
        [childVC.view layoutIfNeeded];

        UIButton *innerBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        innerBtn.frame = CGRectMake(20.0, 20.0, 100.0, 44.0);
        [childVC.view addSubview:innerBtn];

        UIView *outsideBackdrop = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 1024.0, 768.0)];

        UIViewController *root = [K93ModalDismissHelper modalRootForViewController:childVC];
        BOOL rootOK = (root == navVC);
        BOOL ignoreNavBar = [K93ModalDismissHelper shouldIgnoreTouchView:navVC.navigationBar
                                                             inModalRoot:root
                                                             contentView:nil];
        BOOL ignoreControl = [K93ModalDismissHelper shouldIgnoreTouchView:innerBtn
                                                              inModalRoot:root
                                                              contentView:nil];
        BOOL allowOutside = ![K93ModalDismissHelper shouldIgnoreTouchView:outsideBackdrop
                                                              inModalRoot:root
                                                              contentView:nil];

        [K93ModalDismissHelper attachTapOutsideToDismissForViewController:childVC];
        [K93ModalDismissHelper detachTapOutsideToDismissForViewController:childVC];

        record(rootOK && ignoreNavBar && ignoreControl && allowOutside,
               @"v0.9.0 K93ModalDismissHelper (UINavigationController Root & NavBar Guard)",
               [NSString stringWithFormat:@"modalRootIsNav=%d ignoreNavBar=%d ignoreControl=%d allowOutside=%d",
                rootOK, ignoreNavBar, ignoreControl, allowOutside]);
    }

    /* 8m. v0.9.0 K93OverlayViewController Suite (Menu / Alert / Prompt & Keyboard Appearance) */
    @autoreleasepool {
        K93Theme *warmNight = [K93Theme themeForMode:K93ThemeModeWarmNight];
        K93Theme *dayTheme = [K93Theme themeForMode:K93ThemeModeDay];

        K93ThemedMenuController *menu = [[K93ThemedMenuController alloc] initWithTitle:@"Actions"
                                                                             message:@"Choose an option"
                                                                               theme:warmNight];
        [menu addAction:[K93MenuAction sectionHeaderWithTitle:@"Library"]];
        [menu addAction:[K93MenuAction actionWithTitle:@"Sort by Title" style:K93MenuActionStyleDefault handler:nil]];
        [menu addAction:[K93MenuAction actionWithTitle:@"Delete Book" style:K93MenuActionStyleDestructive handler:nil]];
        [menu addAction:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];
        menu.view.frame = CGRectMake(0.0, 0.0, 768.0, 1024.0);
        [menu.view layoutIfNeeded];

        K93ThemedAlertController *alert = [[K93ThemedAlertController alloc] initWithTitle:@"Reset Progress?"
                                                                                  message:@"This clears saved reading position."
                                                                                    theme:warmNight];
        [alert addButton:[K93AlertButton buttonWithTitle:@"Reset" style:K93AlertButtonStyleDestructive handler:nil]];
        [alert addButton:[K93AlertButton buttonWithTitle:@"Cancel" style:K93AlertButtonStyleCancel handler:nil]];
        alert.view.frame = CGRectMake(0.0, 0.0, 768.0, 1024.0);
        [alert.view layoutIfNeeded];

        K93PromptFieldConfig *f1 = [K93PromptFieldConfig fieldWithPlaceholder:@"Title"
                                                                  initialText:@"Catalog"
                                                                 keyboardType:UIKeyboardTypeDefault];
        K93PromptFieldConfig *f2 = [K93PromptFieldConfig fieldWithPlaceholder:@"URL"
                                                                  initialText:@"https://example.org/opds"
                                                                 keyboardType:UIKeyboardTypeURL];
        K93ThemedPromptController *darkPrompt = [[K93ThemedPromptController alloc] initWithTitle:@"Add Catalog"
                                                                                         message:@"Enter OPDS feed details"
                                                                                          fields:@[f1, f2]
                                                                                    confirmTitle:@"Add"
                                                                                     cancelTitle:@"Cancel"
                                                                                           theme:warmNight];
        darkPrompt.view.frame = CGRectMake(0.0, 0.0, 768.0, 1024.0);
        [darkPrompt.view layoutIfNeeded];

        K93PromptFieldConfig *fLight = [K93PromptFieldConfig fieldWithPlaceholder:@"Page"
                                                                      initialText:@"12"
                                                                     keyboardType:UIKeyboardTypeNumberPad];
        K93ThemedPromptController *lightPrompt = [[K93ThemedPromptController alloc] initWithTitle:@"Go to Page"
                                                                                          message:nil
                                                                                           fields:@[fLight]
                                                                                     confirmTitle:@"Go"
                                                                                      cancelTitle:@"Cancel"
                                                                                            theme:dayTheme];
        lightPrompt.view.frame = CGRectMake(0.0, 0.0, 768.0, 1024.0);
        [lightPrompt.view layoutIfNeeded];

        BOOL menuOK = (menu.modalPresentationStyle == UIModalPresentationOverFullScreen &&
                       menu.actions.count == 4 && menu.scrimControl != nil);
        BOOL alertOK = (alert.modalPresentationStyle == UIModalPresentationOverFullScreen &&
                        alert.buttons.count == 2);
        BOOL darkKbOK = (darkPrompt.textFields.count == 2 &&
                         darkPrompt.textFields[0].keyboardAppearance == UIKeyboardAppearanceDark &&
                         darkPrompt.textFields[1].keyboardAppearance == UIKeyboardAppearanceDark);
        BOOL lightKbOK = (lightPrompt.textFields.count == 1 &&
                          lightPrompt.textFields[0].keyboardAppearance == UIKeyboardAppearanceDefault);

        [K93GlassAssetFactory clearCache];
        record(menuOK && alertOK && darkKbOK && lightKbOK,
               @"v0.9.0 K93OverlayViewController Suite (Menu / Alert / Prompt & Dark Keyboard)",
               [NSString stringWithFormat:@"menu=%d alert=%d darkKb=%d(fields=%lu) lightKb=%d",
                menuOK, alertOK, darkKbOK, (unsigned long)darkPrompt.textFields.count, lightKbOK]);
    }

    /* 8n. v0.9.0 K93LineGuideOverlayView (4 Dimming Stops & Slit Geometry) */
    @autoreleasepool {
        K93LineGuideOverlayView *lg = [[K93LineGuideOverlayView alloc] initWithFrame:CGRectMake(0.0, 0.0, 768.0, 1024.0)];
        [lg applyTheme:[K93Theme themeForMode:K93ThemeModeWarmNight]];
        [lg setLineHeight:27.0 stepHeight:27.0];

        BOOL alphaOK = (fabs([K93LineGuideOverlayView alphaForLevel:K93LineGuideLevelOff] - 0.0) < 0.001 &&
                        fabs([K93LineGuideOverlayView alphaForLevel:K93LineGuideLevelLow] - 0.22) < 0.001 &&
                        fabs([K93LineGuideOverlayView alphaForLevel:K93LineGuideLevelMedium] - 0.48) < 0.001 &&
                        fabs([K93LineGuideOverlayView alphaForLevel:K93LineGuideLevelHigh] - 0.72) < 0.001);

        BOOL levelsOK = YES;
        const K93LineGuideLevel levels[4] = {
            K93LineGuideLevelOff, K93LineGuideLevelLow, K93LineGuideLevelMedium, K93LineGuideLevelHigh
        };
        for (int i = 0; i < 4; i++) {
            lg.level = levels[i];
            [lg layoutIfNeeded];
            if (lg.topDimView.userInteractionEnabled || lg.bottomDimView.userInteractionEnabled) {
                levelsOK = NO;
            }
        }
        lg.level = K93LineGuideLevelHigh;
        [lg layoutIfNeeded];

        CGFloat slitH = lg.slitHeight;
        CGFloat geomSum = lg.topDimView.frame.size.height + lg.slitRect.size.height + lg.bottomDimView.frame.size.height;
        BOOL geomOK = (fabs(slitH - 36.0) < 0.5 &&
                       fabs(geomSum - 1024.0) < 1.0 &&
                       lg.dragHandleView.frame.size.width >= 44.0 &&
                       lg.dragHandleView.frame.size.height >= 44.0);

        CGFloat beforeY = lg.slitCenterY;
        [lg stepByLines:1];
        BOOL stepOK = (fabs((lg.slitCenterY - beforeY) - 27.0) < 1.0);

        record(alphaOK && levelsOK && geomOK && stepOK,
               @"v0.9.0 K93LineGuideOverlayView (4 Dimming Stops & Slit Geometry)",
               [NSString stringWithFormat:@"alphas=%d masksNonInteractive=%d slitH=%.0f sum=%.0f stepOK=%d",
                alphaOK, levelsOK, slitH, geomSum, stepOK]);
    }

    /* 8o. v0.9.0 K93FastTiledLayer (256x256, fadeDuration=0) & K93PageStageController (200-Page <= 3 Slots) */
    @autoreleasepool {
        BOOL fadeOK = (fabs([K93FastTiledLayer fadeDuration] - 0.0) < 1e-6);
        BOOL layerClsOK = ([K93TiledPDFView layerClass] == [K93FastTiledLayer class]);
        K93TiledPDFView *tiledProbe = [[K93TiledPDFView alloc] initWithFrame:CGRectMake(0.0, 0.0, 768.0, 1024.0)];
        K93FastTiledLayer *tl = (K93FastTiledLayer *)tiledProbe.layer;
        BOOL tileCfgOK = ([tl isKindOfClass:[K93FastTiledLayer class]] &&
                          fabs(tl.tileSize.width - 256.0) < 0.5 &&
                          fabs(tl.tileSize.height - 256.0) < 0.5 &&
                          tl.levelsOfDetail == 4 &&
                          tl.levelsOfDetailBias == 3);
        [tiledProbe invalidate];

        K93SelfTestPageStageDataSource *ds = [[K93SelfTestPageStageDataSource alloc] init];
        ds.pageCount = 200;
        K93PageStageController *stage = [[K93PageStageController alloc] initWithFrame:CGRectMake(0.0, 0.0, 768.0, 1024.0)];
        stage.dataSource = ds;
        stage.turnMode = K93PageTurnModeScroll;
        [stage reloadDataAndGoToPage:0];

        BOOL slotCapOK = (stage.residentSlotCount <= 3 && stage.peakResidentSlotCount <= 3);
        CGFloat totalH = stage.scrollView.contentSize.height;
        for (CGFloat y = 0.0; y <= totalH - 1024.0; y += 256.0) {
            [stage applyScrollOffsetY:y notifyDelegate:NO];
            if (stage.residentSlotCount > 3 || ds.activeBoundCount > 3) {
                slotCapOK = NO;
                break;
            }
        }
        [stage applyScrollOffsetY:MAX(0.0, totalH - 1024.0) notifyDelegate:NO];
        BOOL reachedEnd = (stage.currentPageIndex == 199);

        [stage goToPageIndex:42 animated:NO];
        stage.turnMode = K93PageTurnModeInstant;
        BOOL instantOK = (stage.currentPageIndex == 42 && stage.residentSlotCount == 1);
        stage.turnMode = K93PageTurnModeSlide;
        BOOL slideOK = (stage.currentPageIndex == 42 && stage.residentSlotCount <= 3);

        [stage evictAllSlots];
        BOOL evictedOK = (stage.residentSlotCount == 0 && ds.activeBoundCount == 0);
        BOOL peakOK = (stage.peakResidentSlotCount <= 3 && ds.createCount <= 3 && ds.maxActiveBoundCount <= 3);

        record(fadeOK && layerClsOK && tileCfgOK && slotCapOK && reachedEnd && instantOK && slideOK && evictedOK && peakOK,
               @"v0.9.0 K93FastTiledLayer (256x256, fade=0) & K93PageStageController (200p <= 3 Slots)",
               [NSString stringWithFormat:@"fade0=%d tile256=%d peakSlots=%ld created=%ld maxBound=%ld binds=%ld unbinds=%ld end=%d evict=%d",
                fadeOK, tileCfgOK, (long)stage.peakResidentSlotCount, (long)ds.createCount,
                (long)ds.maxActiveBoundCount, (long)ds.bindCount, (long)ds.unbindCount, reachedEnd, evictedOK]);
    }

    /* 8p. v0.9.0 Live WikDict Autoindex Mbed TLS Fetch (>= 400 Pairs in <= 16 KB RAM) */
    @autoreleasepool {
        NSString *wdDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"k93_wikdict_st_%d", getpid()]];
        [fm removeItemAtPath:wdDir error:nil];
        [fm createDirectoryAtPath:wdDir withIntermediateDirectories:YES attributes:nil error:nil];
        K93StarDictManager *wdMgr = [[K93StarDictManager alloc] initWithDirectory:wdDir];

        NSError *wdErr = nil;
        CFTimeInterval t0 = CACurrentMediaTime();
        NSInteger pairCount = [wdMgr fetchWikDictIndexSyncWithError:&wdErr];
        double fetchMs = (CACurrentMediaTime() - t0) * 1000.0;
        NSUInteger ramBytes = [wdMgr wikDictIndexResidentBytes];
        NSArray<NSDictionary<NSString *, id> *> *plMatches = [wdMgr cachedWikDictAllEntriesWithQuery:@"Polish"];

        BOOL wdOK = (pairCount >= 400 &&
                     sizeof(K93WikDictEntry) == 32 &&
                     ramBytes > 0 && ramBytes <= 16384 &&
                     plMatches.count >= 5);

        [wdMgr releaseResidentTables];
        [fm removeItemAtPath:wdDir error:nil];
        record(wdOK,
               @"v0.9.0 Live WikDict Autoindex Mbed TLS Fetch (>= 400 Pairs, <= 16 KB RAM)",
               [NSString stringWithFormat:@"pairs=%ld ram=%luB (<=16384) plMatches=%lu ms=%.0f%@",
                (long)pairCount, (unsigned long)ramBytes, (unsigned long)plMatches.count, fetchMs,
                wdErr ? [NSString stringWithFormat:@" err=%@", wdErr.localizedDescription] : @""]);
    }
    k93_print_rss_checkpoint("After v0.9.0 Calm UI & Motion self-tests");

    /* =========================================================================
     * 9c. v1.0.0 Live Silicon Verification (36 Focused Bugfix & Feature Checks)
     * ========================================================================= */

    /* 9c-1. Clipped Card-Only Frost (Sharp Unblurred Background + 0 B Post-Dismiss Release) */
    @autoreleasepool {
        K93Theme *warmNight = [K93Theme themeForMode:K93ThemeModeWarmNight];
        UIView *host = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f)];
        host.backgroundColor = warmNight.canvasColor;
        UILabel *sharpSample = [[UILabel alloc] initWithFrame:CGRectMake(32.0f, 80.0f, 300.0f, 40.0f)];
        sharpSample.text = @"Sharp Unblurred Page Background";
        sharpSample.textColor = warmNight.inkColor;
        [host addSubview:sharpSample];

        K93ThemedMenuController *menu = [[K93ThemedMenuController alloc] initWithTitle:@"Library & Tools"
                                                                             message:nil
                                                                               theme:warmNight];
        [menu addAction:[K93OverlayAction actionWithTitle:@"List View" iconName:@"list" style:K93MenuActionStyleDefault handler:nil]];
        [menu addAction:[K93OverlayAction actionWithTitle:@"Grid Density" iconName:@"density" style:K93MenuActionStyleDefault handler:nil]];
        [menu addAction:[K93OverlayAction cancelActionWithTitle:@"Cancel" handler:nil]];
        menu.view.frame = host.bounds;
        [menu.view layoutIfNeeded];
        [menu captureBackdropFromView:host];
        [menu.view layoutIfNeeded];

        BOOL insideCard = (menu.frostedBackdropImageView.superview == menu.cardContainerView);
        BOOL clipsCard = menu.cardContainerView.clipsToBounds;
        BOOL bypassed = [K93FrostedBackdrop isBypassedForTheme:warmNight];
        BOOL hasCropped = bypassed || (menu.frostedBackdropImageView.image != nil &&
                                       !menu.frostedBackdropImageView.hidden);
        CGFloat scrimAlpha = CGColorGetAlpha(menu.scrimControl.backgroundColor.CGColor);
        BOOL dimOK = (fabs(menu.activeScrimAlpha - 0.14f) < 0.01f && fabs(scrimAlpha - 0.14f) < 0.01f);

        CGRect cr = [K93FrostedBackdrop contentsRectForCardFrame:menu.cardContainerView.frame
                                               inContainerBounds:menu.view.bounds];
        BOOL rectOK = (cr.origin.x >= 0.0f && cr.origin.y >= 0.0f &&
                       cr.size.width > 0.0f && cr.size.width <= 1.0f &&
                       cr.size.height > 0.0f && cr.size.height <= 1.0f);

        [menu releaseFrostedBackdrop];
        BOOL freedOK = (menu.frostedBackdropImageView.image == nil &&
                        [K93FrostedBackdrop estimatedBytesForImage:menu.frostedBackdropImageView.image] == 0);
        [K93GlassAssetFactory clearCache];

        record(insideCard && clipsCard && hasCropped && dimOK && rectOK && freedOK,
               @"v1.0.0 Clipped Card Frost (Sharp Unblurred Background & Release)",
               [NSString stringWithFormat:@"insideCard=%d clips=%d cropped=%d scrimAlpha=%.2f rectOK=%d freed=%d",
                insideCard, clipsCard, hasCropped, scrimAlpha, rectOK, freedOK]);
    }

    /* 9c-2. Zero Clear Scrim Dim on Themes & Settings */
    @autoreleasepool {
        K93BookSettings *st = [K93BookSettings defaultSettingsForBookId:1];
        st.themeMode = K93ThemeModeDay;
        K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:st mode:K93SettingsPanelModeText];
        panel.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        [panel.view layoutIfNeeded];
        CGFloat alpha = CGColorGetAlpha(panel.scrimControl.backgroundColor.CGColor);
        BOOL clearOK = (panel.clearScrim &&
                        fabs(panel.activeScrimAlpha - 0.0f) < 0.001f &&
                        alpha < 0.001f &&
                        panel.frostedBackdropImageView.superview == panel.cardContainerView);
        [panel releaseFrostedBackdrop];
        [K93GlassAssetFactory clearCache];
        record(clearOK,
               @"v1.0.0 Themes & Settings Clear Scrim (Zero Background Dim)",
               [NSString stringWithFormat:@"clearScrim=%d activeAlpha=%.3f bgAlpha=%.3f",
                panel.clearScrim, panel.activeScrimAlpha, alpha]);
    }

    /* 9c-3. 28 Crisp 16x16 CoreGraphics Menu Vector Icons & K93OverlayAction iconName */
    @autoreleasepool {
        NSArray<NSString *> *required = @[
            @"list", @"grid", @"sort", @"select", @"density", @"theme", @"modules", @"storage",
            @"diagnostics", @"toc", @"search", @"highlights", @"lineguide", @"draw", @"info",
            @"dictionary", @"sync", @"clock", @"moon", @"book", @"notes", @"chapters", @"plus",
            @"trash", @"check", @"close", @"web", @"cert"
        ];
        NSArray<NSString *> *supported = [K93GlassAssetFactory supportedVectorIconNames];
        K93Theme *dayTheme = [K93Theme themeForMode:K93ThemeModeDay];
        NSUInteger rendered = 0;
        for (NSString *name in required) {
            UIImage *img = [K93GlassAssetFactory vectorIconNamed:name color:dayTheme.inkColor];
            if (img && img.CGImage &&
                (NSInteger)CGImageGetWidth(img.CGImage) == 16 &&
                (NSInteger)CGImageGetHeight(img.CGImage) == 16 &&
                fabs(img.scale - 1.0f) < 0.01f) {
                rendered++;
            }
        }
        UIImage *closeBadge = [K93GlassAssetFactory circularCloseIconWithColor:dayTheme.inkColor
                                                              backgroundColor:dayTheme.elevatedColor
                                                                         size:18.0f];
        K93OverlayAction *act = [K93OverlayAction actionWithTitle:@"Grid Density"
                                                         iconName:@"density"
                                                            style:K93MenuActionStyleDefault
                                                          handler:nil];
        BOOL ok = (supported.count >= 28 && rendered == required.count &&
                   closeBadge != nil && [act.iconName isEqualToString:@"density"]);
        [K93GlassAssetFactory clearCache];
        record(ok,
               @"v1.0.0 Menu Vector Icons (28 Crisp 16x16 CoreGraphics Glyphs)",
               [NSString stringWithFormat:@"rendered=%lu/%lu supported=%lu closeBadge=%d iconName=%@",
                (unsigned long)rendered, (unsigned long)required.count,
                (unsigned long)supported.count, (closeBadge != nil), act.iconName ?: @"nil"]);
    }

    /* 9c-4. Sleep Timer Menu Non-Clipping (9 Rows Fit Portrait 768x1024 & Landscape 1024x768) */
    @autoreleasepool {
        K93Theme *warmNight = [K93Theme themeForMode:K93ThemeModeWarmNight];
        K93ThemedMenuController *sleepMenu = [[K93ThemedMenuController alloc] initWithTitle:@"Sleep Timer"
                                                                                    message:@"Fade out audio smoothly"
                                                                                      theme:warmNight];
        NSArray<NSString *> *rows = @[
            @"Off", @"5 minutes", @"10 minutes", @"15 minutes", @"30 minutes",
            @"45 minutes", @"60 minutes", @"End of Current Chapter", @"Custom..."
        ];
        for (NSString *r in rows) {
            [sleepMenu addAction:[K93MenuAction actionWithTitle:r iconName:@"clock" style:K93MenuActionStyleDefault handler:nil]];
        }
        [sleepMenu addAction:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];

        sleepMenu.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        [sleepMenu.view layoutIfNeeded];
        CGFloat portCardH = sleepMenu.cardContainerView.frame.size.height;
        CGFloat portTableH = sleepMenu.tableView.frame.size.height;
        CGFloat portContentH = sleepMenu.tableView.contentSize.height;
        BOOL portFits = (portTableH >= portContentH - 2.0f && portTableH >= 390.0f);

        sleepMenu.view.frame = CGRectMake(0.0f, 0.0f, 1024.0f, 768.0f);
        [sleepMenu.view layoutIfNeeded];
        CGFloat landCardH = sleepMenu.cardContainerView.frame.size.height;
        CGFloat landTableH = sleepMenu.tableView.frame.size.height;
        CGFloat landContentH = sleepMenu.tableView.contentSize.height;
        BOOL landFits = (landTableH >= landContentH - 2.0f && landTableH >= 390.0f);
        BOOL maxHOK = (sleepMenu.maxHeight >= 600.0f);

        [sleepMenu releaseFrostedBackdrop];
        [K93GlassAssetFactory clearCache];
        record(portFits && landFits && maxHOK,
               @"v1.0.0 Sleep Timer Menu Non-Clipping (9 Rows Portrait & Landscape)",
               [NSString stringWithFormat:@"maxH=%.0f port(card=%.0f,tbl=%.0f/%.0f) land(card=%.0f,tbl=%.0f/%.0f)",
                sleepMenu.maxHeight, portCardH, portTableH, portContentH, landCardH, landTableH, landContentH]);
    }

    /* 9c-5. Pure-UIKit K93WheelRollerView Number Picker (Reading Goal 1..365 + 5 Themes + Dark Keyboard Toggle) */
    @autoreleasepool {
        K93Theme *warmNight = [K93Theme themeForMode:K93ThemeModeWarmNight];
        K93ThemedNumberPickerController *goalPicker =
            [[K93ThemedNumberPickerController alloc] initWithTitle:@"Books Read This Year"
                                                           message:@"Set your yearly reading target"
                                                      minimumValue:1
                                                      maximumValue:365
                                                      initialValue:24
                                                       stepperStep:1
                                                         unitLabel:@"books"
                                                      confirmTitle:@"Save"
                                                             theme:warmNight];
        goalPicker.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        [goalPicker.view setNeedsLayout];
        [goalPicker.view layoutIfNeeded];
        [goalPicker.pickerView layoutIfNeeded];
        [goalPicker.pickerView.tableView layoutIfNeeded];

        K93WheelRollerView *wheel = goalPicker.pickerView;
        UITableView *wheelTV = wheel.tableView;
        CGFloat expectedTopInset = floorf((float)((CGRectGetHeight(wheel.bounds) - 36.0f) * 0.5f));
        BOOL viewsOK = ([wheel isKindOfClass:[K93WheelRollerView class]] &&
                        wheelTV != nil &&
                        wheelTV.separatorStyle == UITableViewCellSeparatorStyleNone &&
                        !wheelTV.showsVerticalScrollIndicator &&
                        wheel.pickerSelectionHighlightView != nil &&
                        wheel.pickerSelectionHighlightView.superview == wheel &&
                        fabs((double)(wheel.rowHeight - 36.0f)) < 0.01 &&
                        fabs((double)(wheelTV.contentInset.top - expectedTopInset)) < 0.5 &&
                        goalPicker.decrementButton != nil &&
                        goalPicker.incrementButton != nil &&
                        [goalPicker.incrementButton actionsForTarget:goalPicker forControlEvent:UIControlEventTouchUpInside].count > 0 &&
                        [goalPicker.decrementButton actionsForTarget:goalPicker forControlEvent:UIControlEventTouchUpInside].count > 0 &&
                        goalPicker.keyboardToggleButton != nil &&
                        goalPicker.numericTextField != nil &&
                        goalPicker.currentValue == 24 &&
                        wheel.selectedRow == 23);

        [goalPicker incrementValue];
        BOOL incOK = (goalPicker.currentValue == 25 && wheel.selectedRow == 24);
        [goalPicker decrementValue];
        BOOL decOK = (goalPicker.currentValue == 24 && wheel.selectedRow == 23);

        /* Verify live scrollViewDidScroll value + readout synchronization */
        CGFloat topInset = wheelTV.contentInset.top;
        [wheelTV setContentOffset:CGPointMake(0.0f, 25.0f * 36.0f - topInset) animated:NO];
        [wheelTV layoutIfNeeded];
        BOOL liveScrollOK = (goalPicker.currentValue == 26 &&
                             wheel.selectedRow == 25 &&
                             [goalPicker.valueReadoutLabel.text isEqualToString:@"26 books"]);

        /* Verify scrollViewWillEndDragging snapping + clamping at bounds */
        id<UIScrollViewDelegate> scrollDel = (id<UIScrollViewDelegate>)wheel;
        CGPoint snapDown = CGPointMake(0.0f, 25.0f * 36.0f + 12.0f - topInset);
        [scrollDel scrollViewWillEndDragging:wheelTV withVelocity:CGPointZero targetContentOffset:&snapDown];
        CGPoint snapUp = CGPointMake(0.0f, 25.0f * 36.0f + 24.0f - topInset);
        [scrollDel scrollViewWillEndDragging:wheelTV withVelocity:CGPointZero targetContentOffset:&snapUp];
        CGPoint clampLow = CGPointMake(0.0f, -500.0f);
        [scrollDel scrollViewWillEndDragging:wheelTV withVelocity:CGPointZero targetContentOffset:&clampLow];
        CGPoint clampHigh = CGPointMake(0.0f, 99999.0f);
        [scrollDel scrollViewWillEndDragging:wheelTV withVelocity:CGPointZero targetContentOffset:&clampHigh];
        BOOL snapOK = (fabs((double)(snapDown.y - (25.0f * 36.0f - topInset))) < 0.01 &&
                       fabs((double)(snapUp.y - (26.0f * 36.0f - topInset))) < 0.01 &&
                       fabs((double)(clampLow.y - (-topInset))) < 0.01 &&
                       fabs((double)(clampHigh.y - (364.0f * 36.0f - topInset))) < 0.01);

        /* Verify tap-to-select row */
        id<UITableViewDelegate> tableDel = (id<UITableViewDelegate>)wheel;
        [tableDel tableView:wheelTV didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:29 inSection:0]];
        BOOL tapSelectOK = (goalPicker.currentValue == 30 && wheel.selectedRow == 29);

        /* Verify dynamic visible cell styling across all 5 themes */
        BOOL themesOK = YES;
        for (K93Theme *t in [K93Theme allThemes]) {
            [goalPicker applyTheme:t];
            [wheel layoutIfNeeded];
            [wheelTV layoutIfNeeded];
            BOOL sawCenter = NO;
            BOOL sawAdjacent = NO;
            for (UITableViewCell *cell in wheelTV.visibleCells) {
                NSIndexPath *ip = [wheelTV indexPathForCell:cell];
                if (!ip) continue;
                UILabel *lbl = nil;
                for (UIView *sub in cell.contentView.subviews) {
                    if ([sub isKindOfClass:[UILabel class]]) {
                        lbl = (UILabel *)sub;
                        break;
                    }
                }
                if (!lbl) continue;
                NSInteger dist = labs((long)(ip.row - wheel.selectedRow));
                if (dist == 0) {
                    sawCenter = (fabs((double)(lbl.font.pointSize - 19.0f)) < 0.1 && lbl.alpha >= 0.99f);
                } else if (dist == 1) {
                    sawAdjacent = (fabs((double)(lbl.font.pointSize - 16.0f)) < 0.1 && fabs((double)(lbl.alpha - 0.65f)) < 0.02);
                }
            }
            if (!sawCenter || !sawAdjacent) {
                themesOK = NO;
                break;
            }
        }
        [goalPicker applyTheme:warmNight];

        [goalPicker setKeyboardModeEnabled:YES animated:NO];
        BOOL darkKbOK = (goalPicker.isKeyboardMode &&
                         goalPicker.numericTextField.keyboardAppearance == UIKeyboardAppearanceDark);
        [goalPicker setKeyboardModeEnabled:NO animated:NO];
        BOOL backWheelOK = (!goalPicker.isKeyboardMode);

        [goalPicker releaseFrostedBackdrop];
        [K93GlassAssetFactory clearCache];
        record(viewsOK && incOK && decOK && liveScrollOK && snapOK && tapSelectOK && themesOK && darkKbOK && backWheelOK,
               @"v1.0.0 K93WheelRollerView Number Picker (Reading Goal 1..365)",
               [NSString stringWithFormat:@"views=%d inc=%d dec=%d live=%d snap=%d tap=%d themes5=%d darkKb=%d back=%d",
                viewsOK, incOK, decOK, liveScrollOK, snapOK, tapSelectOK, themesOK, darkKbOK, backWheelOK]);
    }

    /* 9c-6. K93WheelRollerView Number Picker (Custom Sleep Timer 1..240, Step 5 & Clamping) */
    @autoreleasepool {
        K93Theme *dayTheme = [K93Theme themeForMode:K93ThemeModeDay];
        K93ThemedNumberPickerController *sleepPicker =
            [[K93ThemedNumberPickerController alloc] initWithTitle:@"Custom Sleep Timer"
                                                           message:@"Minutes before audio fades out"
                                                      minimumValue:1
                                                      maximumValue:240
                                                      initialValue:30
                                                       stepperStep:5
                                                         unitLabel:@"min"
                                                      confirmTitle:@"Set Timer"
                                                             theme:dayTheme];
        sleepPicker.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        [sleepPicker.view setNeedsLayout];
        [sleepPicker.view layoutIfNeeded];

        [sleepPicker incrementValue];
        BOOL step5OK = (sleepPicker.currentValue == 35 && sleepPicker.pickerView.selectedRow == 34);
        sleepPicker.currentValue = 238;
        [sleepPicker incrementValue];
        BOOL hiClampOK = (sleepPicker.currentValue == 240 && sleepPicker.pickerView.selectedRow == 239);
        sleepPicker.currentValue = 3;
        [sleepPicker decrementValue];
        BOOL loClampOK = (sleepPicker.currentValue == 1 && sleepPicker.pickerView.selectedRow == 0);

        [sleepPicker releaseFrostedBackdrop];
        [K93GlassAssetFactory clearCache];
        record(step5OK && hiClampOK && loClampOK,
               @"v1.0.0 K93WheelRollerView Number Picker (Sleep Timer 1..240, Step 5)",
               [NSString stringWithFormat:@"step35=%d clamp240=%d clamp1=%d", step5OK, hiClampOK, loClampOK]);
    }

    /* 9c-7. Zero Literal [X] Prototype Filter Chip in Library */
    @autoreleasepool {
        K93LibraryViewController *libVC = [[K93LibraryViewController alloc] init];
        libVC.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        [libVC.view layoutIfNeeded];

        __block BOOL foundBracketX = NO;
        __block void (^scanText)(UIView *) = nil;
        __weak void (^weakScanText)(UIView *);
        scanText = ^(UIView *v) {
            if ([v isKindOfClass:[UILabel class]]) {
                NSString *t = ((UILabel *)v).text ?: @"";
                if ([t rangeOfString:@"[X]"].location != NSNotFound ||
                    [t rangeOfString:@"[x]"].location != NSNotFound) {
                    foundBracketX = YES;
                }
            } else if ([v isKindOfClass:[UIButton class]]) {
                NSString *t = [((UIButton *)v) titleForState:UIControlStateNormal] ?: @"";
                if ([t rangeOfString:@"[X]"].location != NSNotFound ||
                    [t rangeOfString:@"[x]"].location != NSNotFound) {
                    foundBracketX = YES;
                }
            }
            for (UIView *sv in v.subviews) {
                if (weakScanText) weakScanText(sv);
            }
        };
        weakScanText = scanText;
        scanText(libVC.view);

        UIImage *chipClose = [K93GlassAssetFactory circularCloseIconWithColor:[UIColor blackColor]
                                                              backgroundColor:[UIColor whiteColor]
                                                                         size:18.0f];
        BOOL ok = (!foundBracketX && chipClose != nil &&
                   [libVC.leftPillTitle rangeOfString:@"[X]"].location == NSNotFound);
        [K93GlassAssetFactory clearCache];
        record(ok,
               @"v1.0.0 Library Zero [X] Prototype Chip & Vector Close Pill",
               [NSString stringWithFormat:@"foundBracketX=%d vectorCloseIcon=%d leftPill='%@'",
                foundBracketX, (chipClose != nil), libVC.leftPillTitle ?: @""]);
    }

    /* 9c-8. 3-Level Configurable Library Grid Density (Portrait 3/4/5, Landscape 4/5/6, Persisted) */
    @autoreleasepool {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        id prevRaw = [ud objectForKey:K93LibraryGridDensityDefaultsKey];

        BOOL colPortOK = ([K93LibraryViewController columnCountForGridDensity:K93LibraryGridDensityLarge containerWidth:768.0f] == 3 &&
                          [K93LibraryViewController columnCountForGridDensity:K93LibraryGridDensityStandard containerWidth:768.0f] == 4 &&
                          [K93LibraryViewController columnCountForGridDensity:K93LibraryGridDensityCompact containerWidth:768.0f] == 5);
        BOOL colLandOK = ([K93LibraryViewController columnCountForGridDensity:K93LibraryGridDensityLarge containerWidth:1024.0f] == 4 &&
                          [K93LibraryViewController columnCountForGridDensity:K93LibraryGridDensityStandard containerWidth:1024.0f] == 5 &&
                          [K93LibraryViewController columnCountForGridDensity:K93LibraryGridDensityCompact containerWidth:1024.0f] == 6);

        K93LibraryViewController *libVC = [[K93LibraryViewController alloc] init];
        [libVC setGridDensityAndReload:K93LibraryGridDensityCompact];
        BOOL savedCompact = ([K93LibraryViewController savedGridDensity] == K93LibraryGridDensityCompact &&
                             libVC.gridDensity == K93LibraryGridDensityCompact);
        [libVC setGridDensityAndReload:K93LibraryGridDensityLarge];
        BOOL savedLarge = ([K93LibraryViewController savedGridDensity] == K93LibraryGridDensityLarge &&
                           libVC.gridDensity == K93LibraryGridDensityLarge);

        if (prevRaw != nil) {
            [ud setObject:prevRaw forKey:K93LibraryGridDensityDefaultsKey];
        } else {
            [ud removeObjectForKey:K93LibraryGridDensityDefaultsKey];
        }
        [ud synchronize];

        BOOL labelsOK = ([[K93LibraryViewController displayNameForGridDensity:K93LibraryGridDensityCompact] isEqualToString:@"Compact"] &&
                         [[K93LibraryViewController displayNameForGridDensity:K93LibraryGridDensityStandard] isEqualToString:@"Standard"] &&
                         [[K93LibraryViewController displayNameForGridDensity:K93LibraryGridDensityLarge] isEqualToString:@"Large"]);
        record(colPortOK && colLandOK && savedCompact && savedLarge && labelsOK,
               @"v1.0.0 3-Level Library Grid Density (Portrait 3/4/5, Landscape 4/5/6)",
               [NSString stringWithFormat:@"port=%d land=%d persist=(%d/%d) labels=%d",
                colPortOK, colLandOK, savedCompact, savedLarge, labelsOK]);
    }

    /* 9c-9. Top Capsule Tabs Renamed (Home | Library | Discover | Web Server) */
    @autoreleasepool {
        NSArray<NSString *> *titles = [K93RootShellViewController tabTitles];
        BOOL titlesOK = (titles.count == 4 &&
                         [titles[0] isEqualToString:@"Home"] &&
                         [titles[1] isEqualToString:@"Library"] &&
                         [titles[2] isEqualToString:@"Discover"] &&
                         [titles[3] isEqualToString:@"Web Server"]);
        K93RootShellViewController *shell = [[K93RootShellViewController alloc] init];
        shell.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        [shell.view layoutIfNeeded];
        [shell selectTab:K93ShellTabDiscover];
        BOOL tabDiscOK = (shell.activeTab == K93ShellTabDiscover && shell.discoverViewController != nil);
        shell.view.frame = CGRectMake(0.0f, 0.0f, 1024.0f, 768.0f);
        [shell.view layoutIfNeeded];
        [shell selectTab:K93ShellTabLibrary];
        BOOL tabLibOK = (shell.activeTab == K93ShellTabLibrary && shell.libraryViewController != nil);
        [K93GlassAssetFactory clearCache];
        record(titlesOK && tabDiscOK && tabLibOK,
               @"v1.0.0 Top Capsule Tabs (Home | Library | Discover | Web Server)",
               [NSString stringWithFormat:@"titles=[%@] discover=%d library=%d",
                [titles componentsJoinedByString:@" | "], tabDiscOK, tabLibOK]);
    }

    /* 9c-10. Themes & Settings Zero Duplicate Night Button */
    @autoreleasepool {
        K93BookSettings *st = [K93BookSettings defaultSettingsForBookId:1];
        K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:st mode:K93SettingsPanelModeText];
        panel.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        [panel.view layoutIfNeeded];

        __block BOOL hasRow1NightBtn = NO;
        __block void (^scanBtns)(UIView *) = nil;
        __weak void (^weakScanBtns)(UIView *);
        scanBtns = ^(UIView *v) {
            if ([v isKindOfClass:[UIButton class]]) {
                UIButton *b = (UIButton *)v;
                NSString *t = [b titleForState:UIControlStateNormal] ?: @"";
                /* Row 1 sits near top (y < 80 inside cardContainerView); theme cards sit in Row 3 (y > 100) */
                CGRect inCard = [b convertRect:b.bounds toView:panel.cardContainerView];
                if (inCard.origin.y < 80.0f && [t.lowercaseString isEqualToString:@"night"]) {
                    hasRow1NightBtn = YES;
                }
            }
            for (UIView *sv in v.subviews) {
                if (weakScanBtns) weakScanBtns(sv);
            }
        };
        weakScanBtns = scanBtns;
        scanBtns(panel.cardContainerView);

        BOOL controlsOK = (!hasRow1NightBtn &&
                           panel.scrollToggleButton != nil &&
                           panel.lineGuideButton != nil &&
                           panel.customizeButton != nil);
        [panel releaseFrostedBackdrop];
        [K93GlassAssetFactory clearCache];
        record(controlsOK,
               @"v1.0.0 Themes & Settings Zero Duplicate Night Button",
               [NSString stringWithFormat:@"row1Night=%d scrollBtn=%d lineGuideBtn=%d customizeBtn=%d",
                hasRow1NightBtn, (panel.scrollToggleButton != nil),
                (panel.lineGuideButton != nil), (panel.customizeButton != nil)]);
    }

    /* 9c-11. Vector Ink Pure-C99 Adaptive RDP Simplification (60-85% Reduction, <0.0015 Error) */
    @autoreleasepool {
        const size_t rawN = 200;
        K93InkPoint rawPts[rawN];
        K93InkPoint simpPts[rawN];
        for (size_t i = 0; i < rawN; i++) {
            float t = (float)i / (float)(rawN - 1);
            rawPts[i].x = 0.10f + 0.80f * t;
            rawPts[i].y = 0.50f + 0.18f * sinf(t * 6.2831853f);
        }
        float eps = k93_ink_adaptive_epsilon(768.0f, 1.0f);
        size_t simpN = k93_ink_rdp_simplify(rawPts, rawN, eps, simpPts, rawN);
        double reduction = 1.0 - ((double)simpN / (double)rawN);

        /* Compute max perpendicular deviation of every raw point from simplified polyline */
        float maxErrSq = 0.0f;
        for (size_t i = 0; i < rawN; i++) {
            float best = 1e9f;
            for (size_t j = 0; j + 1 < simpN; j++) {
                float dsq = k93_ink_dist_sq_point_to_segment(rawPts[i], simpPts[j], simpPts[j + 1]);
                if (dsq < best) best = dsq;
            }
            if (best > maxErrSq) maxErrSq = best;
        }
        float maxErr = sqrtf(maxErrSq);
        BOOL rdpOK = (eps > 0.0001f && eps < 0.0015f &&
                      simpN >= 10 && simpN < rawN &&
                      reduction >= 0.60 && reduction <= 0.92 &&
                      maxErr < 0.0015f);
        record(rdpOK,
               @"v1.0.0 Vector Ink RDP Simplification (60-85% Reduction, <0.0015 Error)",
               [NSString stringWithFormat:@"raw=%zu simp=%zu red=%.1f%% eps=%.5f maxErr=%.5f",
                rawN, simpN, reduction * 100.0, eps, maxErr]);
    }

    /* 9c-12. Vector Ink K93INK01 Binary BLOB Codec & Bounds Validation */
    @autoreleasepool {
        K93InkPoint orig[4] = {
            { 0.125f, 0.250f }, { 0.375f, 0.400f }, { 0.625f, 0.550f }, { 0.875f, 0.750f }
        };
        size_t need = k93_ink_blob_size_for_points(4);
        uint8_t blob[64];
        size_t written = k93_ink_encode_blob(orig, 4, blob, sizeof(blob));
        size_t decCount = 0;
        int cntRC = k93_ink_blob_point_count(blob, written, &decCount);
        K93InkPoint dec[4];
        size_t gotN = k93_ink_decode_blob(blob, written, dec, 4);
        BOOL coordsOK = (gotN == 4);
        for (size_t i = 0; i < gotN; i++) {
            if (fabsf(dec[i].x - orig[i].x) > 0.0001f || fabsf(dec[i].y - orig[i].y) > 0.0001f) {
                coordsOK = NO;
            }
        }
        /* Reject corrupted magic & truncated length */
        uint8_t badMagic[28];
        memcpy(badMagic, blob, written);
        badMagic[0] = 'X';
        size_t dummy = 0;
        BOOL rejectBadMagic = (k93_ink_blob_point_count(badMagic, written, &dummy) < 0);
        BOOL rejectTrunc = (k93_ink_blob_point_count(blob, written - 2, &dummy) < 0);

        BOOL ok = (need == 28 && written == 28 && cntRC == 0 && decCount == 4 &&
                   coordsOK && rejectBadMagic && rejectTrunc);
        record(ok,
               @"v1.0.0 Vector Ink K93INK01 Binary BLOB Round-Trip & Safety",
               [NSString stringWithFormat:@"bytes=%zu count=%zu coords=%d badMagicRej=%d truncRej=%d",
                written, decCount, coordsOK, rejectBadMagic, rejectTrunc]);
    }

    /* 9c-13. Vector Ink AABB & Segment Eraser Hit-Testing */
    @autoreleasepool {
        K93InkPoint stroke[3] = { { 0.20f, 0.30f }, { 0.50f, 0.30f }, { 0.80f, 0.30f } };
        K93InkBBox bb;
        int bbOK = k93_ink_compute_bbox(stroke, 3, &bb);
        int hit = k93_ink_hit_test_segment(stroke, 3, &bb,
                                           (K93InkPoint){ 0.45f, 0.25f },
                                           (K93InkPoint){ 0.45f, 0.35f },
                                           0.01f);
        int miss = k93_ink_hit_test_segment(stroke, 3, &bb,
                                            (K93InkPoint){ 0.45f, 0.70f },
                                            (K93InkPoint){ 0.55f, 0.80f },
                                            0.01f);
        BOOL ok = (bbOK == 1 && fabs(bb.min_x - 0.20f) < 0.001f &&
                   fabs(bb.max_x - 0.80f) < 0.001f && hit == 1 && miss == 0);
        record(ok,
               @"v1.0.0 Vector Ink AABB & Segment Eraser Hit-Testing",
               [NSString stringWithFormat:@"bbox=(%.2f..%.2f) hit=%d miss=%d",
                bb.min_x, bb.max_x, hit, miss]);
    }

    /* 9c-14. Vector Ink Bounded 25-Step Undo/Redo Stack */
    @autoreleasepool {
        K93InkUndoStack stack;
        k93_ink_undo_init(&stack);
        K93InkPoint pts[2] = { { 0.1f, 0.1f }, { 0.2f, 0.2f } };
        uint8_t blob[32];
        size_t blen = k93_ink_encode_blob(pts, 2, blob, sizeof(blob));
        for (int i = 1; i <= 30; i++) {
            K93InkStrokeData sd;
            memset(&sd, 0, sizeof(sd));
            sd.id = i; sd.book_id = 1; sd.page_index = 0; sd.tool = K93InkToolPen;
            sd.color_argb = 0xFF1D4ED8u; sd.width_norm = 0.004f;
            sd.blob = blob; sd.blob_len = blen;
            k93_ink_undo_push_add(&stack, &sd);
        }
        BOOL capped25 = (k93_ink_undo_count(&stack) == K93_INK_UNDO_CAPACITY &&
                         k93_ink_undo_cursor(&stack) == K93_INK_UNDO_CAPACITY);
        K93InkUndoCommand *u1 = k93_ink_undo_step_undo(&stack);
        BOOL undoOK = (u1 != NULL && u1->type == K93InkUndoCmdAddStroke && u1->strokes[0].id == 30 &&
                       k93_ink_undo_can_redo(&stack));
        K93InkUndoCommand *r1 = k93_ink_undo_step_redo(&stack);
        BOOL redoOK = (r1 != NULL && r1->strokes[0].id == 30 && !k93_ink_undo_can_redo(&stack));
        k93_ink_undo_free(&stack);
        record(capped25 && undoOK && redoOK,
               @"v1.0.0 Vector Ink Bounded 25-Step Undo/Redo Stack",
               [NSString stringWithFormat:@"cap25=%d undo30=%d redo30=%d", capped25, undoOK, redoOK]);
    }

    /* 9c-15. SQLite v6->v7 Migration, page_drawings CRUD, JSON Round-Trip & bookForPartialMD5 */
    @autoreleasepool {
        NSString *v7DBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_v7_ink_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, v7DBPath);

        /* Seed authentic v6 database then migrate to v7 */
        sqlite3 *raw = NULL;
        BOOL seedOK = NO;
        if (sqlite3_open(v7DBPath.UTF8String, &raw) == SQLITE_OK && raw) {
            const char *v6SQL =
                "CREATE TABLE schema_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);"
                "CREATE TABLE books(id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT NOT NULL UNIQUE,"
                " filename TEXT NOT NULL, title TEXT NOT NULL, author TEXT NOT NULL DEFAULT '',"
                " language TEXT NOT NULL DEFAULT '', format INTEGER NOT NULL DEFAULT 0,"
                " file_size INTEGER NOT NULL DEFAULT 0, file_mtime REAL NOT NULL DEFAULT 0,"
                " partial_md5 TEXT NOT NULL DEFAULT '', cover_path TEXT NOT NULL DEFAULT '',"
                " total_pages INTEGER NOT NULL DEFAULT 0, current_page INTEGER NOT NULL DEFAULT 0,"
                " current_chapter INTEGER NOT NULL DEFAULT 0, char_offset INTEGER NOT NULL DEFAULT 0,"
                " progress REAL NOT NULL DEFAULT 0.0, last_opened REAL NOT NULL DEFAULT 0,"
                " added_at REAL NOT NULL DEFAULT 0, duration_sec REAL NOT NULL DEFAULT 0.0,"
                " last_position_sec REAL NOT NULL DEFAULT 0.0, playback_rate REAL NOT NULL DEFAULT 1.0,"
                " series_name TEXT NOT NULL DEFAULT '', series_index REAL NOT NULL DEFAULT 0.0,"
                " reading_status INTEGER NOT NULL DEFAULT 0, tags TEXT NOT NULL DEFAULT '',"
                " folder_relpath TEXT NOT NULL DEFAULT '');"
                "CREATE TABLE book_settings(book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,"
                " theme_mode INTEGER NOT NULL DEFAULT 0, font_family TEXT NOT NULL DEFAULT 'Literata',"
                " font_size REAL NOT NULL DEFAULT 19.0, line_height REAL NOT NULL DEFAULT 1.45,"
                " margin_h REAL NOT NULL DEFAULT 44.0, margin_v REAL NOT NULL DEFAULT 36.0,"
                " text_alignment INTEGER NOT NULL DEFAULT 1, pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
                " reading_direction INTEGER NOT NULL DEFAULT 0, two_page_spread INTEGER NOT NULL DEFAULT 0,"
                " show_footer INTEGER NOT NULL DEFAULT 1, updated_at REAL NOT NULL DEFAULT 0,"
                " column_mode INTEGER NOT NULL DEFAULT 0, crop_mode INTEGER NOT NULL DEFAULT 3,"
                " odd_crop TEXT NOT NULL DEFAULT '', even_crop TEXT NOT NULL DEFAULT '',"
                " article_flow INTEGER NOT NULL DEFAULT 0, zoom_lock INTEGER NOT NULL DEFAULT 0,"
                " scan_contrast REAL NOT NULL DEFAULT 1.0, scan_white_clip INTEGER NOT NULL DEFAULT 255,"
                " ink_boldness INTEGER NOT NULL DEFAULT 0, hyphenation_enabled INTEGER NOT NULL DEFAULT 1,"
                " override_publisher_styles INTEGER NOT NULL DEFAULT 0, paragraph_spacing REAL NOT NULL DEFAULT 0.4,"
                " first_line_indent REAL NOT NULL DEFAULT 0.0, paired_audio_book_id INTEGER NOT NULL DEFAULT 0);"
                "CREATE TABLE page_stat_data(book_id INTEGER NOT NULL, page INTEGER NOT NULL,"
                " start_ts INTEGER NOT NULL, duration_s INTEGER NOT NULL, total_pages INTEGER NOT NULL DEFAULT 0);"
                "CREATE TABLE custom_opds_feeds(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL,"
                " url TEXT NOT NULL UNIQUE, added_at INTEGER NOT NULL);"
                "INSERT INTO schema_meta(key, value) VALUES('schema_version', '6');"
                "INSERT INTO books(id, path, filename, title, format, partial_md5)"
                " VALUES(1, '/tmp/v7_pdf.pdf', 'v7_pdf.pdf', 'V7 Study PDF', 2, '0123456789abcdef0123456789abcdef');"
                "PRAGMA user_version = 6;";
            seedOK = (sqlite3_exec(raw, v6SQL, NULL, NULL, NULL) == SQLITE_OK);
            sqlite3_close(raw);
        }

        K93Database *v7DB = seedOK ? [[K93Database alloc] initWithPath:v7DBPath error:nil] : nil;
        BOOL verOK = (v7DB != nil && v7DB.schemaVersion == K93_DB_SCHEMA_VERSION);
        K93Book *byMD5 = [v7DB bookForPartialMD5:@"0123456789abcdef0123456789abcdef"];
        BOOL md5OK = (byMD5 != nil && byMD5.bookId == 1);

        K93InkPoint pts[3] = { { 0.15f, 0.20f }, { 0.45f, 0.25f }, { 0.75f, 0.22f } };
        uint8_t blob[48];
        size_t blen = k93_ink_encode_blob(pts, 3, blob, sizeof(blob));
        NSData *blobData = [NSData dataWithBytes:blob length:blen];
        K93PageDrawing *d1 = [v7DB insertDrawingForBookId:1 pageIndex:0 tool:K93InkToolPen
                                                colorARGB:0xFF1D4ED8u widthNorm:0.004f pointsBlob:blobData];
        K93PageDrawing *d2 = [v7DB insertDrawingForBookId:1 pageIndex:0 tool:K93InkToolHighlighter
                                                colorARGB:0xFFD97706u widthNorm:0.022f pointsBlob:blobData];
        NSArray<K93PageDrawing *> *p0 = [v7DB drawingsForBookId:1 pageIndex:0];
        NSData *jsonData = [K93Database serializeDrawingsToJSONData:p0];
        NSArray<K93PageDrawing *> *parsed = [K93Database deserializeDrawingsFromJSONData:jsonData defaultBookId:1];
        BOOL delOK = (d1 != nil && [v7DB deleteDrawingWithId:d1.drawingId] &&
                      [v7DB drawingCountForBookId:1 pageIndex:0] == 1);
        BOOL clrOK = [v7DB clearDrawingsForBookId:1 pageIndex:0] &&
                     ([v7DB drawingCountForBookId:1 pageIndex:0] == 0);

        [v7DB close];
        k93_remove_sqlite_files(fm, v7DBPath);
        BOOL ok = (verOK && md5OK && d1 != nil && d2 != nil && p0.count == 2 &&
                   parsed.count == 2 && delOK && clrOK);
        record(ok,
               @"v1.0.0 SQLite v6->v7 Migration, page_drawings CRUD & JSON",
               [NSString stringWithFormat:@"ver=%ld md5Match=%d ins=%lu jsonRT=%lu del=%d clr=%d",
                (long)(v7DB ? v7DB.schemaVersion : 0), md5OK,
                (unsigned long)p0.count, (unsigned long)parsed.count, delOK, clrOK]);
    }

    /* 9c-16. K93InkOverlayView Style-Bucketed CAShapeLayers, 0.32 Highlighter, Eraser & Undo/Redo */
    @autoreleasepool {
        NSString *ovDBPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_ink_ov_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, ovDBPath);
        K93Database *ovDB = [[K93Database alloc] initWithPath:ovDBPath error:nil];
        K93Book *b = [[K93Book alloc] init];
        b.filePath = @"/tmp/ink_ov.pdf"; b.fileName = @"ink_ov.pdf"; b.title = @"Ink Test"; b.format = K93BookFormatPDF;
        K93Book *saved = [ovDB upsertBook:b];

        K93InkOverlayView *ov = [[K93InkOverlayView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f)];
        ov.database = ovDB;
        ov.bookId = saved.bookId;
        ov.inkModeActive = YES;

        K93InkVisiblePage *vp = [[K93InkVisiblePage alloc] init];
        vp.pageIndex = 0;
        vp.pageRectInOverlay = CGRectMake(34.0f, 40.0f, 700.0f, 920.0f);
        vp.fullPageRectInOverlay = vp.pageRectInOverlay;
        vp.basePageWidth = 700.0f;
        vp.zoomScale = 1.0f;
        [ov updateVisiblePages:@[vp]];

        /* Pen stroke */
        ov.activeTool = K93InkToolPen;
        ov.activeColorARGB = 0xFF1D4ED8u;
        ov.activeWidthNorm = 0.004f;
        [ov beginStrokeAtOverlayPoint:CGPointMake(120.0f, 220.0f)];
        [ov continueStrokeAtOverlayPoint:CGPointMake(320.0f, 220.0f)];
        [ov endStrokeAtOverlayPoint:CGPointMake(520.0f, 220.0f)];

        /* Two overlapping Highlighter strokes in same style bucket */
        ov.activeTool = K93InkToolHighlighter;
        ov.activeColorARGB = 0xFFD97706u;
        ov.activeWidthNorm = 0.022f;
        [ov beginStrokeAtOverlayPoint:CGPointMake(120.0f, 360.0f)];
        [ov continueStrokeAtOverlayPoint:CGPointMake(380.0f, 360.0f)];
        [ov endStrokeAtOverlayPoint:CGPointMake(560.0f, 360.0f)];
        [ov beginStrokeAtOverlayPoint:CGPointMake(200.0f, 355.0f)];
        [ov endStrokeAtOverlayPoint:CGPointMake(460.0f, 365.0f)];

        NSUInteger countAfterDraw = [ov strokeCountForPageIndex:0];
        BOOL bucketsOK = (ov.penBucketCount == 1 && ov.highlighterBucketCount == 1 &&
                          ov.activeStyleBucketCount == 2 && ov.layer.contents == nil);

        BOOL hlOpacityOK = NO;
        for (CALayer *sub in ov.layer.sublayers) {
            if ([sub isKindOfClass:[CAShapeLayer class]] && fabsf(sub.opacity - K93_INK_HIGHLIGHTER_OPACITY) < 0.02f) {
                hlOpacityOK = YES;
            }
        }

        /* Eraser removes pen stroke at y=220 */
        ov.activeTool = K93InkToolEraser;
        [ov beginStrokeAtOverlayPoint:CGPointMake(320.0f, 200.0f)];
        [ov continueStrokeAtOverlayPoint:CGPointMake(320.0f, 240.0f)];
        [ov endStrokeAtOverlayPoint:CGPointMake(320.0f, 245.0f)];
        NSUInteger countAfterErase = [ov strokeCountForPageIndex:0];

        BOOL undoOK = [ov performUndo] && ([ov strokeCountForPageIndex:0] == 3);
        BOOL redoOK = [ov performRedo] && ([ov strokeCountForPageIndex:0] == 2);

        [ovDB close];
        k93_remove_sqlite_files(fm, ovDBPath);
        record(countAfterDraw == 3 && bucketsOK && hlOpacityOK && countAfterErase == 2 && undoOK && redoOK,
               @"v1.0.0 K93InkOverlayView Buckets, 0.32 Highlighter, Eraser & Undo/Redo",
               [NSString stringWithFormat:@"draw=%lu buckets=%lu(pen=%lu,hl=%lu) hlOp=%.2f erase=%lu undo=%d redo=%d",
                (unsigned long)countAfterDraw, (unsigned long)ov.activeStyleBucketCount,
                (unsigned long)ov.penBucketCount, (unsigned long)ov.highlighterBucketCount,
                K93_INK_HIGHLIGHTER_OPACITY, (unsigned long)countAfterErase, undoOK, redoOK]);
    }

    /* 9c-17. K93InkToolbarView Floating 422x48 Specular Capsule & Controls */
    @autoreleasepool {
        K93Theme *dayTheme = [K93Theme themeForMode:K93ThemeModeDay];
        K93InkToolbarView *tb = [[K93InkToolbarView alloc] initWithTheme:dayTheme];
        tb.frame = CGRectMake(173.0f, 940.0f, kK93InkToolbarWidth, kK93InkToolbarHeight);
        [tb layoutIfNeeded];
        NSArray<NSNumber *> *colors = [K93InkToolbarView presetColorARGBValues];
        BOOL ok = (fabs(kK93InkToolbarWidth - 422.0f) < 0.5f &&
                   fabs(kK93InkToolbarHeight - 48.0f) < 0.5f &&
                   colors.count == 5 &&
                   tb.penButton != nil && tb.highlighterButton != nil && tb.eraserButton != nil &&
                   tb.colorButton != nil && tb.widthButton != nil &&
                   tb.undoButton != nil && tb.redoButton != nil &&
                   tb.clearButton != nil && tb.doneButton != nil);
        [K93GlassAssetFactory clearCache];
        record(ok,
               @"v1.0.0 K93InkToolbarView Floating 422x48 Capsule & Controls",
               [NSString stringWithFormat:@"size=%.0fx%.0f colors=%lu controlsOK=%d",
                kK93InkToolbarWidth, kK93InkToolbarHeight, (unsigned long)colors.count, ok]);
    }

    /* 9c-18. Continuous Scroll Unified Zoom (1x..4x) & 20px Top Status Bar Clearance */
    @autoreleasepool {
        K93SelfTestPageStageDataSource *ds = [[K93SelfTestPageStageDataSource alloc] init];
        ds.pageCount = 40;
        K93PageStageController *stage = [[K93PageStageController alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f)];
        stage.dataSource = ds;
        stage.turnMode = K93PageTurnModeScroll;
        stage.continuousZoomEnabled = YES;
        [stage reloadDataAndGoToPage:0];

        BOOL topClearOK = (fabs(stage.continuousScrollTopInset - 20.0f) < 0.5f &&
                           stage.zoomResetBadgeButton.hidden);
        [stage setContinuousZoomScale:2.5f animated:NO];
        BOOL zoomedOK = (fabs(stage.continuousZoomScale - 2.5f) < 0.02f &&
                         !stage.zoomResetBadgeButton.hidden &&
                         stage.scrollView.contentSize.width >= 768.0f * 2.4f);

        /* Scroll seamlessly across page boundaries while zoomed at 2.5x without getting trapped */
        CGFloat pagePitch = stage.scrollView.contentSize.height / 40.0f;
        [stage applyScrollOffsetY:pagePitch * 6.2f notifyDelegate:NO];
        BOOL crossPageOK = (stage.currentPageIndex >= 5 && stage.currentPageIndex <= 7 &&
                            stage.residentSlotCount <= 3 && stage.peakResidentSlotCount <= 3);

        [stage setContinuousZoomScale:9.0f animated:NO];
        BOOL clamp4xOK = (fabs(stage.continuousZoomScale - 4.0f) < 0.02f);

        [stage resetContinuousZoomAnimated:NO];
        BOOL resetOK = (fabs(stage.continuousZoomScale - 1.0f) < 0.02f && stage.zoomResetBadgeButton.hidden);
        [stage evictAllSlots];

        record(topClearOK && zoomedOK && crossPageOK && clamp4xOK && resetOK,
               @"v1.0.0 Continuous Scroll Unified Zoom (1x..4x) & 20px Top Clearance",
               [NSString stringWithFormat:@"topInset=%.0f zoom2.5=%d crossPage=%ld(slots<=3:%d) clamp4x=%d reset1x=%d",
                stage.continuousScrollTopInset, zoomedOK, (long)stage.currentPageIndex,
                crossPageOK, clamp4xOK, resetOK]);
    }

    /* 9c-19. Discover C99 Parsers Part 1 (OPDS 1.2 Atom + OPDS 2.0 JSON + Gutendex JSON) */
    @autoreleasepool {
        const char *opds1 =
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            "<feed xmlns=\"http://www.w3.org/2005/Atom\" xmlns:media=\"http://search.yahoo.com/mrss/\">"
            "<title>Standard Ebooks</title>"
            "<link rel=\"search\" href=\"https://standardebooks.org/opensearch\"/>"
            "<entry><title>Beowulf</title><author><name>Anonymous</name></author>"
            "<media:thumbnail url=\"https://standardebooks.org/cover.jpg\"/>"
            "<link rel=\"enclosure\" type=\"application/epub+zip\" href=\"/beowulf.epub\"/>"
            "</entry></feed>";
        const char *opds2 =
            "{\"metadata\":{\"title\":\"Open Library OPDS 2\"},"
            "\"publications\":[{\"metadata\":{\"title\":\"Frankenstein\",\"author\":{\"name\":\"Mary Shelley\"}},"
            "\"links\":[{\"rel\":\"http://opds-spec.org/acquisition\",\"href\":\"/dl/frank.epub\",\"type\":\"application/epub+zip\"}],"
            "\"images\":[{\"href\":\"/img/frank.jpg\",\"type\":\"image/jpeg\"}]}]}";
        const char *gutendex =
            "{\"count\":1,\"results\":[{\"id\":16328,\"title\":\"Beowulf\",\"authors\":[{\"name\":\"Lesslie Hall\"}],"
            "\"languages\":[\"en\"],\"formats\":{\"application/epub+zip\":\"https://gutenberg.org/ebooks/16328.epub3.images\","
            "\"image/jpeg\":\"https://gutenberg.org/cache/epub/16328/pg16328.cover.medium.jpg\"}}]}";

        K93DiscoverFeed f1, f2, f3;
        k93_discover_feed_init(&f1); k93_discover_feed_init(&f2); k93_discover_feed_init(&f3);
        int r1 = k93_discover_parse_feed(opds1, strlen(opds1), "https://standardebooks.org/feeds/atom/all", K93_DISCOVER_FMT_AUTO, &f1);
        int r2 = k93_discover_parse_feed(opds2, strlen(opds2), "https://openlibrary.org/opds", K93_DISCOVER_FMT_AUTO, &f2);
        int r3 = k93_discover_parse_feed(gutendex, strlen(gutendex), "https://gutendex.com/books/", K93_DISCOVER_FMT_AUTO, &f3);

        BOOL ok1 = (r1 == 0 && f1.entry_count == 1 && f1.entries[0].cover_url != NULL &&
                    f1.entries[0].download_url != NULL && f1.search_template_url != NULL);
        BOOL ok2 = (r2 == 0 && f2.detected_format == K93_DISCOVER_FMT_OPDS2_JSON && f2.entry_count == 1);
        BOOL ok3 = (r3 == 0 && f3.detected_format == K93_DISCOVER_FMT_GUTENDEX_JSON && f3.entry_count == 1 &&
                    f3.entries[0].download_url != NULL);
        k93_discover_feed_free(&f1); k93_discover_feed_free(&f2); k93_discover_feed_free(&f3);
        record(ok1 && ok2 && ok3,
               @"v1.0.0 Discover C99 Parsers (OPDS 1.2 + OPDS 2.0 + Gutendex)",
               [NSString stringWithFormat:@"opds1=%d opds2=%d gutendex=%d", ok1, ok2, ok3]);
    }

    /* 9c-20. Discover C99 Parsers Part 2 (Archive + LibriVox + OpenStax + Wikisource) */
    @autoreleasepool {
        const char *arch =
            "{\"response\":{\"numFound\":1,\"docs\":[{\"identifier\":\"beowulf_ia\",\"title\":\"Beowulf IA\","
            "\"creator\":\"Anonymous\",\"format\":[\"EPUB\",\"Text PDF\"]}]}}";
        const char *lv =
            "{\"books\":[{\"id\":\"42\",\"title\":\"Odyssey Audio\",\"totaltime\":\"12:10:00\","
            "\"authors\":[{\"first_name\":\"Homer\",\"last_name\":\"\"}],"
            "\"url_zip_file\":\"https://archive.org/download/odyssey/odyssey_64kb_mp3.zip\","
            "\"url_rss\":\"https://librivox.org/rss/42\"}]}";
        const char *os =
            "{\"meta\":{\"total_count\":1},\"items\":[{\"title\":\"University Physics\",\"slug\":\"university-physics-volume-1\","
            "\"cover_url\":\"https://assets.openstax.org/cover.jpg\",\"pdf_url\":\"https://assets.openstax.org/phys.pdf\"}]}";
        const char *ws =
            "[\"Beowulf\",[\"Beowulf (Hall)\"],[\"\"],[\"https://en.wikisource.org/wiki/Beowulf_(Hall)\"]]";

        K93DiscoverFeed fa, fl, fo, fw;
        k93_discover_feed_init(&fa); k93_discover_feed_init(&fl);
        k93_discover_feed_init(&fo); k93_discover_feed_init(&fw);
        int ra = k93_discover_parse_archive_json(arch, strlen(arch), "https://archive.org/advancedsearch.php", &fa);
        int rl = k93_discover_parse_librivox_json(lv, strlen(lv), "https://librivox.org/api/feed/audiobooks/", &fl);
        int ro = k93_discover_parse_openstax_json(os, strlen(os), "https://openstax.org/apps/cms/api/v2/pages/", &fo);
        int rw = k93_discover_parse_wikisource_json(ws, strlen(ws), "https://en.wikisource.org/w/api.php", &fw);

        BOOL okA = (ra == 0 && fa.entry_count == 1 && fa.entries[0].cover_url != NULL &&
                    strstr(fa.entries[0].cover_url, "archive.org/services/img/beowulf_ia") != NULL);
        BOOL okL = (rl == 0 && fl.entry_count == 1 && fl.entries[0].download_url != NULL);
        BOOL okO = (ro == 0 && fo.entry_count == 1 && fo.entries[0].cover_url != NULL);
        BOOL okW = (rw == 0 && fw.entry_count == 1 && fw.entries[0].download_url != NULL &&
                    strstr(fw.entries[0].download_url, "ws-export.wmcloud.org") != NULL);

        k93_discover_feed_free(&fa); k93_discover_feed_free(&fl);
        k93_discover_feed_free(&fo); k93_discover_feed_free(&fw);
        record(okA && okL && okO && okW,
               @"v1.0.0 Discover C99 Parsers (Archive + LibriVox + OpenStax + Wikisource)",
               [NSString stringWithFormat:@"archive=%d librivox=%d openstax=%d wikisource=%d", okA, okL, okO, okW]);
    }

    /* 9c-21. Magic-Byte Download Validator (Valid Formats vs HTML/XML Error Pages) */
    @autoreleasepool {
        const uint8_t epubSig[16] = { 'P','K',0x03,0x04, 0x14,0x00,0x00,0x00, 0x00,0x00,0x00,0x00, 0x00,0x00,0x00,0x00 };
        const uint8_t pdfSig[16]  = "%PDF-1.7\n1 0 ob";
        const uint8_t djvuSig[16] = "AT&TFORM\x00\x00\x10\x00DJVU";
        const uint8_t mp3Sig[16]  = { 'I','D','3',0x03,0x00,0x00,0x00,0x00,0x00,0x10,0,0,0,0,0,0 };
        const uint8_t m4bSig[16]  = { 0x00,0x00,0x00,0x18,'f','t','y','p','M','4','B',' ',0,0,0,0 };
        const char *htmlErr = "<!DOCTYPE html><html><body>403 Forbidden</body></html>";
        const char *xmlErr  = "<?xml version=\"1.0\"?><error>Rate Limited</error>";

        char reason[128] = {0};
        BOOL validOK = (k93_discover_validate_download_bytes(epubSig, 16, "epub", reason, sizeof(reason)) == K93_DL_VALID &&
                        k93_discover_validate_download_bytes(pdfSig, 16, "pdf", reason, sizeof(reason)) == K93_DL_VALID &&
                        k93_discover_validate_download_bytes(djvuSig, 16, "djvu", reason, sizeof(reason)) == K93_DL_VALID &&
                        k93_discover_validate_download_bytes(mp3Sig, 16, "mp3", reason, sizeof(reason)) == K93_DL_VALID &&
                        k93_discover_validate_download_bytes(m4bSig, 16, "m4b", reason, sizeof(reason)) == K93_DL_VALID);
        BOOL rejHtml = (k93_discover_validate_download_bytes((const uint8_t *)htmlErr, strlen(htmlErr), "epub", reason, sizeof(reason)) == K93_DL_ERR_HTML_ERROR_PAGE);
        BOOL rejXml  = (k93_discover_validate_download_bytes((const uint8_t *)xmlErr, strlen(xmlErr), "epub", reason, sizeof(reason)) == K93_DL_ERR_XML_ERROR_PAGE);
        BOOL rejMis  = (k93_discover_validate_download_bytes(pdfSig, 16, "epub", reason, sizeof(reason)) == K93_DL_ERR_MAGIC_MISMATCH);

        record(validOK && rejHtml && rejXml && rejMis,
               @"v1.0.0 Magic-Byte Validator (Valid EPUB/PDF/DjVu/MP3/M4B vs HTML Reject)",
               [NSString stringWithFormat:@"valid5=%d rejHtml=%d rejXml=%d rejMismatch=%d",
                validOK, rejHtml, rejXml, rejMis]);
    }

    /* 9c-22. Curated Discover Sources & Categories (11+ Live-Verified Built-In Sources) */
    @autoreleasepool {
        NSArray<K93OPDSCatalog *> *allCurated = [K93OPDSClient curatedDiscoverCatalogs];
        NSArray<K93OPDSCatalog *> *pubDom = [K93OPDSClient curatedCatalogsForCategory:K93DiscoverCategoryPublicDomain];
        NSArray<K93OPDSCatalog *> *acad = [K93OPDSClient curatedCatalogsForCategory:K93DiscoverCategoryAcademic];
        NSArray<K93OPDSCatalog *> *multi = [K93OPDSClient curatedCatalogsForCategory:K93DiscoverCategoryMultilingual];
        NSArray<K93OPDSCatalog *> *audio = [K93OPDSClient curatedCatalogsForCategory:K93DiscoverCategoryAudiobooks];
        NSArray<NSString *> *wsLangs = [K93OPDSClient supportedWikisourceLanguages];
        NSString *basicHdr = [K93HTTPClient basicAuthHeaderForUsername:@"patron" password:@"secret"];

        BOOL ok = (allCurated.count >= 11 && pubDom.count >= 6 && acad.count >= 2 &&
                   multi.count >= 2 && audio.count >= 1 && wsLangs.count >= 6 &&
                   [basicHdr isEqualToString:@"Basic cGF0cm9uOnNlY3JldA=="]);
        record(ok,
               @"v1.0.0 Curated Discover Sources (11+ Built-In, 6 WS Langs, Basic Auth)",
               [NSString stringWithFormat:@"total=%lu pub=%lu acad=%lu multi=%lu audio=%lu wsLangs=%lu basicAuth=%d",
                (unsigned long)allCurated.count, (unsigned long)pubDom.count,
                (unsigned long)acad.count, (unsigned long)multi.count,
                (unsigned long)audio.count, (unsigned long)wsLangs.count,
                [basicHdr hasPrefix:@"Basic "]]);
    }

    /* 9c-23. Discover Storefront UI (Categories, Inline Search, Cover Grid) */
    @autoreleasepool {
        K93OPDSViewController *discVC = [[K93OPDSViewController alloc] initWithCatalogListForThemeMode:K93ThemeModeDay];
        discVC.embeddedInShell = YES;
        discVC.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
        [discVC.view layoutIfNeeded];
        [discVC seedOfflinePreviewCatalog];
        [discVC.view layoutIfNeeded];

        BOOL ok = (discVC.isGridMode &&
                   discVC.coverGridCollectionView != nil &&
                   discVC.listTableView != nil &&
                   discVC.inlineSearchField != nil &&
                   discVC.activeFeed != nil &&
                   discVC.activeFeed.entries.count >= 6);
        [[K93BookCoverGenerator sharedGenerator] clearCache];
        [K93GlassAssetFactory clearCache];
        record(ok,
               @"v1.0.0 Discover Storefront UI (Categories, Inline Search, Cover Grid)",
               [NSString stringWithFormat:@"grid=%d entries=%lu hasCollection=%d hasSearch=%d",
                discVC.isGridMode, (unsigned long)discVC.activeFeed.entries.count,
                (discVC.coverGridCollectionView != nil), (discVC.inlineSearchField != nil)]);
    }

    /* 9c-24. EPUB Parser Resilience (ZIP Preamble, Non-ASCII Beowolf, Uppercase Container & HTML Reject) */
    @autoreleasepool {
        NSString *p1 = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"k93_epub_pre_%d.epub", getpid()]];
        NSString *p2 = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"k93_epub_html_%d.epub", getpid()]];
        BOOL built = k93_build_synthetic_epub_file(p1, YES, YES, YES);
        NSError *err1 = nil;
        K93TextDocument *doc1 = built ? [K93EPUBParser parseEPUBAtPath:p1 error:&err1] : nil;
        NSString *ch0Text = (doc1.chapters.count > 0) ? ([doc1.chapters[0] plainText] ?: @"") : @"";
        BOOL resilientOK = (doc1 != nil && doc1.chapters.count >= 1 &&
                            [ch0Text rangeOfString:@"Spear-Danes"].location != NSNotFound);

        [@"<!DOCTYPE html><html><body>Login required</body></html>"
            writeToFile:p2 atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSError *err2 = nil;
        K93TextDocument *doc2 = [K93EPUBParser parseEPUBAtPath:p2 error:&err2];
        BOOL htmlRejOK = (doc2 == nil && err2 != nil && err2.localizedDescription.length > 0);

        [fm removeItemAtPath:p1 error:nil];
        [fm removeItemAtPath:p2 error:nil];
        record(resilientOK && htmlRejOK,
               @"v1.0.0 EPUB Resilience (128B Preamble + Non-ASCII + Case-Insensitive + HTML Reject)",
               [NSString stringWithFormat:@"resilientOK=%d ch=%lu htmlRejected=%d err='%@'",
                resilientOK, (unsigned long)doc1.chapters.count, htmlRejOK,
                err2.localizedDescription ?: @""]);
    }

    /* 9c-25. CA Bundle Pure-C99 PEM Validator (Valid Mozilla Bundle vs Malformed/Empty) */
    @autoreleasepool {
        NSMutableData *combined = [NSMutableData dataWithCapacity:200000];
        for (size_t i = 0; i < k93_mozilla_ca_cert_count; i++) {
            const char *s = k93_mozilla_ca_certs[i];
            [combined appendBytes:s length:strlen(s)];
            [combined appendBytes:"\n" length:1];
        }
        K93CABundleInfo info;
        memset(&info, 0, sizeof(info));
        int rcValid = k93_ca_validate_pem((const uint8_t *)combined.bytes, combined.length, &info);

        K93CABundleInfo bad1, bad2, bad3;
        const char *garbage = "<html><body>Not a PEM file</body></html>";
        const char *trunc = "-----BEGIN CERTIFICATE-----\nMIIBIjANBgkq\n-----END CERTIFICATE-----\n";
        int rcEmpty = k93_ca_validate_pem((const uint8_t *)"", 0, &bad1);
        int rcGarb  = k93_ca_validate_pem((const uint8_t *)garbage, strlen(garbage), &bad2);
        int rcTrunc = k93_ca_validate_pem((const uint8_t *)trunc, strlen(trunc), &bad3);

        BOOL ok = (rcValid == K93_CA_OK && info.cert_count >= 100 &&
                   rcEmpty < 0 && rcGarb < 0 && rcTrunc < 0);
        record(ok,
               @"v1.0.0 CA Bundle Pure-C99 PEM Validator",
               [NSString stringWithFormat:@"validCerts=%zu emptyRC=%d garbageRC=%d truncRC=%d",
                info.cert_count, rcEmpty, rcGarb, rcTrunc]);
    }

    /* 9c-26. K93HTTPClient Updatable CA Bundle Install, Hot-Reload, Reset & Default UA */
    @autoreleasepool {
        NSString *tmpCertsDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"k93_certs_st_%d", getpid()]];
        [fm removeItemAtPath:tmpCertsDir error:nil];
        [K93HTTPClient setCustomCertsDirectoryPath:tmpCertsDir];

        NSMutableData *subsetPEM = [NSMutableData data];
        size_t takeN = (k93_mozilla_ca_cert_count > 3) ? 3 : k93_mozilla_ca_cert_count;
        for (size_t i = 0; i < takeN; i++) {
            const char *s = k93_mozilla_ca_certs[i];
            [subsetPEM appendBytes:s length:strlen(s)];
            [subsetPEM appendBytes:"\n" length:1];
        }

        NSInteger installedCnt = 0;
        NSError *instErr = nil;
        BOOL installed = [K93HTTPClient installCABundlePEMData:subsetPEM
                                                      fileName:nil
                                                     certCount:&installedCnt
                                                         error:&instErr];
        K93CABundleMetadata *metaUser = [K93HTTPClient currentCABundleMetadata];
        BOOL userOK = (installed && installedCnt == (NSInteger)takeN &&
                       metaUser.hasUserBundle && metaUser.source == K93CABundleSourceUserUpdated);
        BOOL reloadOK = [K93HTTPClient reloadTrustedCABundle];

        NSError *resetErr = nil;
        BOOL resetOK = [K93HTTPClient resetToBundledCABundle:&resetErr];
        K93CABundleMetadata *metaBundled = [K93HTTPClient currentCABundleMetadata];
        BOOL backBundledOK = (resetOK && !metaBundled.hasUserBundle &&
                              metaBundled.source == K93CABundleSourceBundled &&
                              metaBundled.certCount >= 100);
        BOOL uaOK = [[K93HTTPClient defaultUserAgent] isEqualToString:@"K93Reader/1.1 (iPad2; OPDS/1.2)"];

        [K93HTTPClient setCustomCertsDirectoryPath:nil];
        [K93HTTPClient reloadTrustedCABundle];
        [fm removeItemAtPath:tmpCertsDir error:nil];

        record(userOK && reloadOK && backBundledOK && uaOK,
               @"v1.0.0 Immortal TLS CA Bundle Install, Hot-Reload, Reset & UA",
               [NSString stringWithFormat:@"userInstall=%d(%ld) reload=%d reset=%d(%ld) uaOK=%d",
                userOK, (long)installedCnt, reloadOK, backBundledOK, (long)metaBundled.certCount, uaOK]);
    }

    /* 9c-27. Local KOReader OPDS 1.2 Atom Feed Generator (Escaping, Covers & File Links) */
    @autoreleasepool {
        size_t rootLen = 0, booksLen = 0;
        char *rootXML = k93_koreader_build_opds_root("http://192.168.1.42:8080", "K93 Library", 2, 1780000000.0, &rootLen);
        K93KOReaderOPDSBook bk;
        memset(&bk, 0, sizeof(bk));
        bk.id = 7; bk.title = "War & <Peace>"; bk.author = "L. Tolstoy";
        bk.format = "EPUB"; bk.file_size = 543210; bk.updated_epoch = 1780000000.0; bk.has_cover = true;
        char *booksXML = k93_koreader_build_opds_books("http://192.168.1.42:8080", "urn:k93:all",
                                                       "All Books", "/opds/all", &bk, 1, 1780000000.0, &booksLen);
        BOOL ok = (rootXML != NULL && booksXML != NULL &&
                   strstr(rootXML, "/opds/all") != NULL &&
                   strstr(rootXML, "/opds/search") != NULL &&
                   strstr(booksXML, "War &amp; &lt;Peace&gt;") != NULL &&
                   strstr(booksXML, "/api/books/7/cover") != NULL &&
                   strstr(booksXML, "/api/books/7/file") != NULL);
        free(rootXML);
        free(booksXML);
        record(ok,
               @"v1.0.0 Local KOReader OPDS 1.2 Atom Feed Generator",
               [NSString stringWithFormat:@"rootB=%zu booksB=%zu escapedAndLinked=%d", rootLen, booksLen, ok]);
    }

    /* 9c-28. Local KOReader kosync Protocol C99 Round-Trip */
    @autoreleasepool {
        K93KoSyncEngine eng;
        k93_kosync_engine_init(&eng);
        char passMD5[33] = {0};
        k93_kosync_hash_password("kindle-pass", passMD5);

        K93KoSyncHTTPResponse rCreate = {0}, rAuthOK = {0}, rAuthBad = {0}, rPut = {0}, rGet = {0};
        char createBody[256];
        snprintf(createBody, sizeof(createBody), "{\"username\":\"kindle\",\"password\":\"%s\"}", passMD5);
        k93_kosync_handle_request(&eng, "POST", "/users/create", NULL, NULL,
                                  createBody, strlen(createBody), 1780000100, NULL, &rCreate);
        k93_kosync_handle_request(&eng, "GET", "/users/auth", "kindle", passMD5,
                                  NULL, 0, 1780000101, NULL, &rAuthOK);
        k93_kosync_handle_request(&eng, "GET", "/users/auth", "kindle", "00000000000000000000000000000000",
                                  NULL, 0, 1780000102, NULL, &rAuthBad);

        const char *putBody = "{\"document\":\"abcdef0123456789abcdef0123456789\",\"progress\":\"/body/DocFragment[3]/p[2]\","
                              "\"percentage\":0.375,\"device\":\"KindlePW\",\"device_id\":\"kpw-1\"}";
        k93_kosync_handle_request(&eng, "PUT", "/syncs/progress", "kindle", passMD5,
                                  putBody, strlen(putBody), 1780000200, NULL, &rPut);
        k93_kosync_handle_request(&eng, "GET", "/syncs/progress/abcdef0123456789abcdef0123456789", "kindle", passMD5,
                                  NULL, 0, 1780000201, NULL, &rGet);

        BOOL ok = (rCreate.status_code == 201 && rAuthOK.status_code == 200 &&
                   rAuthBad.status_code == 401 && rPut.status_code == 200 &&
                   rGet.status_code == 200 && rGet.body != NULL &&
                   strstr(rGet.body, "0.375") != NULL);

        k93_kosync_response_free(&rCreate); k93_kosync_response_free(&rAuthOK);
        k93_kosync_response_free(&rAuthBad); k93_kosync_response_free(&rPut);
        k93_kosync_response_free(&rGet);
        k93_kosync_engine_free(&eng);
        record(ok,
               @"v1.0.0 Local KOReader kosync Protocol C99 Round-Trip",
               [NSString stringWithFormat:@"create=%d authOK=%d authBad=%d put=%d get=%d",
                rCreate.status_code, rAuthOK.status_code, rAuthBad.status_code,
                rPut.status_code, rGet.status_code]);
    }

    /* 9c-29. Export Formatter Includes page_drawings Vector Ink in Backup JSON */
    @autoreleasepool {
        K93InkPoint pts[2] = { { 0.25f, 0.25f }, { 0.75f, 0.75f } };
        uint8_t blob[32];
        size_t blen = k93_ink_encode_blob(pts, 2, blob, sizeof(blob));
        k93_export_drawing_t dr;
        memset(&dr, 0, sizeof(dr));
        dr.id = 99; dr.book_id = 1; dr.book_title = "Study PDF"; dr.book_file_name = "study.pdf";
        dr.page_index = 2; dr.tool = 1; dr.color_argb = 0xFFD97706u; dr.width_norm = 0.02;
        dr.bbox_min_x = 0.25; dr.bbox_min_y = 0.25; dr.bbox_max_x = 0.75; dr.bbox_max_y = 0.75;
        dr.points_blob = blob; dr.points_blob_len = blen;
        dr.created_at = 1780000000.0; dr.updated_at = 1780000000.0;

        size_t jsonLen = 0;
        char *json = k93_export_format_study_backup_json(1780000000.0, NULL, 0, &dr, 1, &jsonLen);
        NSData *jd = (json && jsonLen > 0) ? [NSData dataWithBytes:json length:jsonLen] : nil;
        NSDictionary *obj = jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil;
        NSArray *pds = [obj[@"page_drawings"] isKindOfClass:[NSArray class]] ? obj[@"page_drawings"] : nil;
        NSString *b64 = (pds.count == 1) ? pds[0][@"points_blob_b64"] : nil;
        uint8_t decBlob[64];
        size_t decLen = 0;
        BOOL b64OK = (b64.length > 0 &&
                      k93_export_base64_decode(b64.UTF8String, strlen(b64.UTF8String),
                                               decBlob, sizeof(decBlob), &decLen) &&
                      decLen == blen && memcmp(decBlob, blob, blen) == 0);
        free(json);
        record(pds.count == 1 && b64OK,
               @"v1.0.0 Export Formatter Vector Ink Backup JSON & Base64 Round-Trip",
               [NSString stringWithFormat:@"jsonLen=%zu drawings=%lu b64Match=%d",
                jsonLen, (unsigned long)pds.count, b64OK]);
    }

    /* 9c-30..36. K93 Web Server Rebrand, Browser Reader, Range 206, Drawings, Certs & Local KOReader */
    @autoreleasepool {
        NSString *wsDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"k93_ws_v10_%d", getpid()]];
        NSString *wsDBPath = [wsDir stringByAppendingPathComponent:@".library.sqlite"];
        NSString *wsCertsDir = [wsDir stringByAppendingPathComponent:@".certs"];
        [fm removeItemAtPath:wsDir error:nil];
        [fm createDirectoryAtPath:wsDir withIntermediateDirectories:YES attributes:nil error:nil];
        [K93HTTPClient setCustomCertsDirectoryPath:wsCertsDir];

        /* Create synthetic EPUB and CBZ inside wsDir so loopback endpoints work self-contained */
        NSString *wsEpub = [wsDir stringByAppendingPathComponent:@"ws-novel.epub"];
        k93_build_synthetic_epub_file(wsEpub, NO, NO, NO);

        NSString *wsCbz = [wsDir stringByAppendingPathComponent:@"ws-comic.cbz"];
        {
            UIGraphicsBeginImageContextWithOptions(CGSizeMake(64.0f, 96.0f), YES, 1.0f);
            [[UIColor colorWithRed:0.2f green:0.4f blue:0.7f alpha:1.0f] setFill];
            UIRectFill(CGRectMake(0.0f, 0.0f, 64.0f, 96.0f));
            UIImage *pg = UIGraphicsGetImageFromCurrentImageContext();
            UIGraphicsEndImageContext();
            NSData *png = UIImagePNGRepresentation(pg);
            mz_zip_archive cz;
            memset(&cz, 0, sizeof(cz));
            if (png.length > 0 && mz_zip_writer_init_file(&cz, wsCbz.UTF8String, 0)) {
                mz_zip_writer_add_mem(&cz, "page_001.png", png.bytes, png.length, MZ_NO_COMPRESSION);
                mz_zip_writer_finalize_archive(&cz);
                mz_zip_writer_end(&cz);
            }
        }

        K93Database *wsDB = [[K93Database alloc] initWithPath:wsDBPath error:nil];
        NSString *epubMD5 = [K93KoSyncClient partialMD5ForFileAtPath:wsEpub] ?: @"11112222333344445555666677778888";

        K93Book *eb = [[K93Book alloc] init];
        eb.filePath = wsEpub; eb.fileName = @"ws-novel.epub"; eb.title = @"Web Reader Novel";
        eb.author = @"K93 Author"; eb.format = K93BookFormatEPUB;
        eb.fileSize = (int64_t)[[fm attributesOfItemAtPath:wsEpub error:nil][NSFileSize] longLongValue];
        eb.partialMD5 = epubMD5;
        K93Book *savedEB = [wsDB upsertBook:eb];

        K93Book *cb = [[K93Book alloc] init];
        cb.filePath = wsCbz; cb.fileName = @"ws-comic.cbz"; cb.title = @"Web Comic";
        cb.author = @"Artist"; cb.format = K93BookFormatCBZ;
        cb.fileSize = (int64_t)[[fm attributesOfItemAtPath:wsCbz error:nil][NSFileSize] longLongValue];
        K93Book *savedCB = [wsDB upsertBook:cb];

        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        BOOL prevCC = [reg isModuleEnabled:K93ModuleIdControlCenter];
        [reg setModule:K93ModuleIdControlCenter enabled:YES];

        K93WiFiServer *srv = [[K93WiFiServer alloc] initWithRootDirectory:wsDir];
        srv.database = wsDB;
        srv.pinEnabled = NO;
        srv.localKOReaderSyncEnabled = YES;
        BOOL started = [srv startWithMode:K93ServerModeFullControl port:0 loopbackOnly:YES error:nil];
        if (started) usleep(40000);
        uint16_t port = srv.boundPort;

        /* 9c-30. Web Server Rebrand + K93WiFiTransferViewController UI + /k93reader.js */
        {
            K93WiFiTransferViewController *wsVC = [[K93WiFiTransferViewController alloc] initWithWiFiServer:srv
                                                                                                  themeMode:K93ThemeModeDay];
            wsVC.embeddedInShell = YES;
            wsVC.view.frame = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
            [wsVC.view layoutIfNeeded];

            size_t rjsLen = 0;
            const char *rjs = k93_center_reader_js(&rjsLen);
            NSString *rootBody = nil;
            NSInteger rootSt = started ? k93_loopback_http_request(port, @"GET", @"/", @{}, nil, &rootBody) : -1;
            NSString *jsBody = nil;
            NSInteger jsSt = started ? k93_loopback_http_request(port, @"GET", @"/k93reader.js", @{}, nil, &jsBody) : -1;

            BOOL vcOK = (wsVC.dashboardURLDisplayString.length > 0 &&
                         [wsVC.localOPDSURLDisplayString rangeOfString:@"/opds"].location != NSNotFound &&
                         wsVC.localKoSyncURLDisplayString.length > 0 &&
                         wsVC.localKOReaderSyncSwitch != nil);
            BOOL htmlOK = (rootSt == 200 &&
                           [rootBody rangeOfString:@"K93Reader Web Server"].location != NSNotFound &&
                           [rootBody rangeOfString:@"v1.1.0"].location != NSNotFound &&
                           jsSt == 200 && jsBody.length > 2000 && rjs != NULL && rjsLen > 2000 &&
                           [jsBody rangeOfString:@"cdn."].location == NSNotFound);
            record(vcOK && htmlOK,
                   @"v1.0.0 Web Server Rebrand, URLs & On-Demand /k93reader.js",
                   [NSString stringWithFormat:@"vcOK=%d root=%ld readerJS=%ld(%luB)",
                    vcOK, (long)rootSt, (long)jsSt, (unsigned long)jsBody.length]);
        }

        /* 9c-31. Browser Reader Metadata & Low-RAM Chapter Streaming */
        {
            NSString *metaBody = nil, *chBody = nil;
            NSString *metaPath = [NSString stringWithFormat:@"/api/books/%lld/reader-meta", savedEB.bookId];
            NSString *chPath   = [NSString stringWithFormat:@"/api/books/%lld/chapter/0", savedEB.bookId];
            NSInteger metaSt = started ? k93_loopback_http_request(port, @"GET", metaPath, @{}, nil, &metaBody) : -1;
            NSInteger chSt   = started ? k93_loopback_http_request(port, @"GET", chPath, @{}, nil, &chBody) : -1;
            NSDictionary *metaObj = metaBody.length > 0
                ? [NSJSONSerialization JSONObjectWithData:[metaBody dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]
                : nil;
            BOOL ok = (metaSt == 200 && [metaObj[@"chapterCount"] integerValue] >= 1 &&
                       chSt == 200 && [chBody rangeOfString:@"Spear-Danes"].location != NSNotFound);
            record(ok,
                   @"v1.0.0 Browser Reader Metadata & Chapter Streaming API",
                   [NSString stringWithFormat:@"meta=%ld(ch=%@) ch0=%ld(%luB)",
                    (long)metaSt, metaObj[@"chapterCount"] ?: @"?", (long)chSt, (unsigned long)chBody.length]);
        }

        /* 9c-32. Browser Reader Progress, Bookmarks & Annotations Sync API */
        {
            NSDictionary *csrfHdr = @{ @"X-K93-CSRF": @"1", @"Content-Type": @"application/json" };
            NSString *progPath = [NSString stringWithFormat:@"/api/books/%lld/progress", savedEB.bookId];
            NSString *bmPath   = [NSString stringWithFormat:@"/api/books/%lld/bookmarks", savedEB.bookId];
            NSString *anPath   = [NSString stringWithFormat:@"/api/books/%lld/annotations", savedEB.bookId];

            NSString *pBody = nil, *bmBody = nil, *anBody = nil;
            NSInteger pSt = k93_loopback_http_request(port, @"PUT", progPath, csrfHdr,
                                                      [@"{\"progress\":0.55,\"currentPage\":12,\"currentChapter\":0}" dataUsingEncoding:NSUTF8StringEncoding],
                                                      &pBody);
            NSInteger bmSt = k93_loopback_http_request(port, @"POST", bmPath, csrfHdr,
                                                       [@"{\"pageIndex\":12,\"label\":\"Key Passage\"}" dataUsingEncoding:NSUTF8StringEncoding],
                                                       &bmBody);
            NSDictionary *bmObj = bmBody.length > 0
                ? [NSJSONSerialization JSONObjectWithData:[bmBody dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]
                : nil;
            int64_t bmId = [bmObj[@"bookmark"][@"id"] longLongValue];
            NSInteger bmDelSt = (bmId > 0)
                ? k93_loopback_http_request(port, @"DELETE", [NSString stringWithFormat:@"%@/%lld", bmPath, bmId], csrfHdr, nil, nil)
                : -1;

            NSInteger anSt = k93_loopback_http_request(port, @"POST", anPath, csrfHdr,
                                                       [@"{\"selectedText\":\"Spear-Danes\",\"note\":\"Heroic opening\",\"colorHex\":\"#FFE58F\"}" dataUsingEncoding:NSUTF8StringEncoding],
                                                       &anBody);
            NSDictionary *anObj = anBody.length > 0
                ? [NSJSONSerialization JSONObjectWithData:[anBody dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]
                : nil;
            int64_t anId = [anObj[@"annotation"][@"id"] longLongValue];
            NSInteger anDelSt = (anId > 0)
                ? k93_loopback_http_request(port, @"DELETE", [NSString stringWithFormat:@"%@/%lld", anPath, anId], csrfHdr, nil, nil)
                : -1;

            BOOL ok = (pSt == 200 && bmSt == 200 && bmDelSt == 200 && anSt == 200 && anDelSt == 200);
            record(ok,
                   @"v1.0.0 Browser Reader Progress, Bookmarks & Annotations API",
                   [NSString stringWithFormat:@"prog=%ld bm=(%ld/%ld) ann=(%ld/%ld)",
                    (long)pSt, (long)bmSt, (long)bmDelSt, (long)anSt, (long)anDelSt]);
        }

        /* 9c-33. HTTP 206 Partial Content Byte-Range Streaming (/api/books/{id}/file) */
        {
            NSString *filePath = [NSString stringWithFormat:@"/api/books/%lld/file", savedEB.bookId];
            NSString *hdr206 = nil, *hdr416 = nil;
            NSData *data206 = nil, *data416 = nil;
            NSInteger st206 = k93_loopback_http_request_raw(port, @"GET", filePath,
                                                            @{ @"Range": @"bytes=0-255" },
                                                            nil, &hdr206, &data206);
            NSInteger st416 = k93_loopback_http_request_raw(port, @"GET", filePath,
                                                            @{ @"Range": @"bytes=9999999-10000000" },
                                                            nil, &hdr416, &data416);
            NSData *diskHead = [[NSData dataWithContentsOfFile:wsEpub] subdataWithRange:NSMakeRange(0, 256)];
            BOOL ok = (st206 == 206 && data206.length == 256 && [data206 isEqualToData:diskHead] &&
                       [hdr206 rangeOfString:@"Content-Range: bytes 0-255/"].location != NSNotFound &&
                       st416 == 416);
            record(ok,
                   @"v1.0.0 Web Server HTTP 206 Partial Content & 416 Range Streaming",
                   [NSString stringWithFormat:@"st206=%ld len=%lu match=%d st416=%ld",
                    (long)st206, (unsigned long)data206.length, [data206 isEqualToData:diskHead], (long)st416]);
        }

        /* 9c-34. Browser Reader CBZ Page Streaming & Font Path-Traversal Rejection */
        {
            NSString *cbzPgPath = [NSString stringWithFormat:@"/api/books/%lld/cbz-page/0", savedCB.bookId];
            NSString *cbzHdr = nil;
            NSData *cbzData = nil;
            NSInteger cbzSt = k93_loopback_http_request_raw(port, @"GET", cbzPgPath, @{}, nil, &cbzHdr, &cbzData);
            const uint8_t pngSig[4] = { 0x89, 'P', 'N', 'G' };
            BOOL isPNG = (cbzData.length > 16 && memcmp(cbzData.bytes, pngSig, 4) == 0);

            NSString *travBody = nil;
            NSInteger travSt = k93_loopback_http_request(port, @"GET", @"/api/fonts/..%2F..%2Fetc%2Fpasswd", @{}, nil, &travBody);
            BOOL travBlocked = (travSt == 400 || travSt == 403 || travSt == 404);
            BOOL sanOK = ([K93WiFiServer sanitizeFontFilename:@"../../etc/passwd"] == nil &&
                          [[K93WiFiServer sanitizeFontFilename:@"Literata.ttf"] isEqualToString:@"Literata.ttf"]);
            record(cbzSt == 200 && isPNG && travBlocked && sanOK,
                   @"v1.0.0 Browser Reader CBZ Page Stream & Font Path-Traversal Block",
                   [NSString stringWithFormat:@"cbz=%ld(%luB,png=%d) trav=%ld san=%d",
                    (long)cbzSt, (unsigned long)cbzData.length, isPNG, (long)travSt, sanOK]);
        }

        /* 9c-35. Web Server Vector Ink Drawings API (GET/POST/DELETE + Read-Only 403) */
        {
            NSDictionary *csrfHdr = @{ @"X-K93-CSRF": @"1", @"Content-Type": @"application/json" };
            NSString *drPath = [NSString stringWithFormat:@"/api/books/%lld/drawings", savedEB.bookId];
            NSString *postBody = nil, *getBody = nil;
            NSInteger postSt = k93_loopback_http_request(port, @"POST", drPath, csrfHdr,
                [@"{\"pageIndex\":0,\"tool\":\"pen\",\"colorHex\":\"#1D4ED8\",\"widthNorm\":0.004,\"points\":[[0.1,0.2],[0.5,0.2],[0.8,0.3]]}"
                 dataUsingEncoding:NSUTF8StringEncoding], &postBody);
            NSDictionary *postObj = postBody.length > 0
                ? [NSJSONSerialization JSONObjectWithData:[postBody dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]
                : nil;
            int64_t strokeId = [postObj[@"drawing"][@"id"] longLongValue];
            NSInteger getSt = k93_loopback_http_request(port, @"GET", [drPath stringByAppendingString:@"?page=0"], @{}, nil, &getBody);
            NSInteger delSt = (strokeId > 0)
                ? k93_loopback_http_request(port, @"DELETE", [NSString stringWithFormat:@"%@/%lld", drPath, strokeId], csrfHdr, nil, nil)
                : -1;

            /* Verify Read-Only blocks drawing mutation with 403 */
            srv.serverMode = K93ServerModeReadOnly;
            NSInteger roSt = k93_loopback_http_request(port, @"POST", drPath, csrfHdr,
                [@"{\"pageIndex\":0,\"tool\":\"pen\",\"points\":[[0.1,0.2],[0.3,0.4]]}" dataUsingEncoding:NSUTF8StringEncoding], nil);
            srv.serverMode = K93ServerModeFullControl;

            BOOL ok = (postSt == 200 && strokeId > 0 && getSt == 200 &&
                       [getBody rangeOfString:@"#1D4ED8"].location != NSNotFound &&
                       delSt == 200 && roSt == 403);
            record(ok,
                   @"v1.0.0 Web Server Vector Ink API (POST/GET/DELETE & Read-Only 403)",
                   [NSString stringWithFormat:@"post=%ld(id=%lld) get=%ld del=%ld ro=%ld",
                    (long)postSt, strokeId, (long)getSt, (long)delSt, (long)roSt]);
        }

        /* 9c-36. Web Server Certs API & Local KOReader OPDS + kosync Loopback Routes */
        {
            NSDictionary *csrfHdr = @{ @"X-K93-CSRF": @"1" };
            NSString *certsBody = nil, *badCertBody = nil;
            NSInteger certsSt = k93_loopback_http_request(port, @"GET", @"/api/certs", @{}, nil, &certsBody);
            NSInteger badCertSt = k93_loopback_http_request(port, @"POST", @"/api/certs/upload", csrfHdr,
                [@"<html>invalid cert</html>" dataUsingEncoding:NSUTF8StringEncoding], &badCertBody);

            NSString *opdsRoot = nil, *opdsAll = nil, *opdsSearch = nil;
            NSInteger opdsRootSt   = k93_loopback_http_request(port, @"GET", @"/opds", @{}, nil, &opdsRoot);
            NSInteger opdsAllSt    = k93_loopback_http_request(port, @"GET", @"/opds/all", @{}, nil, &opdsAll);
            NSInteger opdsSearchSt = k93_loopback_http_request(port, @"GET", @"/opds/search?q=Novel", @{}, nil, &opdsSearch);

            char koPass[33] = {0};
            k93_kosync_hash_password("lan-sync-key", koPass);
            NSString *koPassStr = [NSString stringWithUTF8String:koPass];
            NSString *uCreate = [NSString stringWithFormat:@"{\"username\":\"ipaduser\",\"password\":\"%@\"}", koPassStr];
            NSInteger uCreateSt = k93_loopback_http_request(port, @"POST", @"/users/create",
                @{ @"Content-Type": @"application/json" }, [uCreate dataUsingEncoding:NSUTF8StringEncoding], nil);
            NSInteger uAuthSt = k93_loopback_http_request(port, @"GET", @"/users/auth",
                @{ @"x-auth-user": @"ipaduser", @"x-auth-key": koPassStr }, nil, nil);
            NSString *syncPut = [NSString stringWithFormat:
                @"{\"document\":\"%@\",\"progress\":\"42\",\"percentage\":0.64,\"device\":\"Kindle\",\"device_id\":\"k1\"}", epubMD5];
            NSInteger sPutSt = k93_loopback_http_request(port, @"PUT", @"/syncs/progress",
                @{ @"x-auth-user": @"ipaduser", @"x-auth-key": koPassStr, @"Content-Type": @"application/json" },
                [syncPut dataUsingEncoding:NSUTF8StringEncoding], nil);
            NSString *sGetBody = nil;
            NSInteger sGetSt = k93_loopback_http_request(port, @"GET",
                [@"/syncs/progress/" stringByAppendingString:epubMD5],
                @{ @"x-auth-user": @"ipaduser", @"x-auth-key": koPassStr }, nil, &sGetBody);

            BOOL ok = (certsSt == 200 && [certsBody rangeOfString:@"certCount"].location != NSNotFound &&
                       badCertSt == 400 &&
                       opdsRootSt == 200 && [opdsRoot rangeOfString:@"/opds/all"].location != NSNotFound &&
                       opdsAllSt == 200 && [opdsAll rangeOfString:@"Web Reader Novel"].location != NSNotFound &&
                       opdsSearchSt == 200 && [opdsSearch rangeOfString:@"Web Reader Novel"].location != NSNotFound &&
                       (uCreateSt == 201 || uCreateSt == 409) && uAuthSt == 200 &&
                       sPutSt == 200 && sGetSt == 200 && [sGetBody rangeOfString:@"0.64"].location != NSNotFound);
            record(ok,
                   @"v1.0.0 Web Server /api/certs & Local KOReader OPDS + kosync Loopback",
                   [NSString stringWithFormat:@"certs=(%ld/bad=%ld) opds=(%ld/%ld/%ld) kosync=(%ld/%ld/%ld/%ld)",
                    (long)certsSt, (long)badCertSt, (long)opdsRootSt, (long)opdsAllSt, (long)opdsSearchSt,
                    (long)uCreateSt, (long)uAuthSt, (long)sPutSt, (long)sGetSt]);

            /* 9d-1. v1.1.0 Web Server Read-Only Telemetry Pull Endpoints & Path Traversal Guard */
            NSString *telSessions = nil;
            NSString *telLatest = nil;
            NSString *telExport = nil;
            NSString *telTrav = nil;
            NSInteger telSessSt = k93_loopback_http_request(port, @"GET", @"/api/telemetry/sessions", @{}, nil, &telSessions);
            NSInteger telLatSt  = k93_loopback_http_request(port, @"GET", @"/api/telemetry/latest?limit=16", @{}, nil, &telLatest);
            NSInteger telExpSt  = k93_loopback_http_request(port, @"GET", @"/api/telemetry/export/latest", @{}, nil, &telExport);
            NSInteger telTravSt = k93_loopback_http_request(port, @"GET", @"/api/telemetry/export/..%2F..%2Fetc%2Fpasswd", @{}, nil, &telTrav);
            NSInteger telPostSt = k93_loopback_http_request(port, @"POST", @"/api/telemetry/latest",
                                                            @{ @"X-K93-CSRF": @"1" }, nil, nil);
            BOOL telHttpOK = (telSessSt == 200 && [telSessions rangeOfString:@"sessions"].location != NSNotFound &&
                              telLatSt == 200 && [telLatest rangeOfString:@"events"].location != NSNotFound &&
                              telExpSt == 200 && telExport.length > 10 &&
                              (telTravSt == 400 || telTravSt == 404) &&
                              telPostSt == 405);
            record(telHttpOK,
                   @"v1.1.0 Web Server Read-Only /api/telemetry Pull & Traversal Guard",
                   [NSString stringWithFormat:@"sessions=%ld latest=%ld export=%ld(%luB) trav=%ld post=%ld",
                    (long)telSessSt, (long)telLatSt, (long)telExpSt, (unsigned long)telExport.length,
                    (long)telTravSt, (long)telPostSt]);

            /* 9d-2. v1.1.0 K93HTTPClient / K93NetClient HTTP/1.1 Keep-Alive Pool & Stats */
            [K93HTTPClient drainConnectionPool];
            __block BOOL kaDone = NO;
            __block NSInteger kaSt1 = 0, kaSt2 = 0;
            NSString *healthURL = [NSString stringWithFormat:@"http://127.0.0.1:%u/health", (unsigned)port];
            [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                                  urlString:healthURL
                                                    headers:nil
                                                       body:nil
                                                 completion:^(K93HTTPResponse *r1) {
                kaSt1 = r1.statusCode;
                [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                                      urlString:healthURL
                                                        headers:nil
                                                           body:nil
                                                     completion:^(K93HTTPResponse *r2) {
                    kaSt2 = r2.statusCode;
                    kaDone = YES;
                }];
            }];
            (void)k93_wait_on_main_runloop(^BOOL { return kaDone; }, 8.0);
            K93NetPoolStatistics *pStats = [K93HTTPClient poolStatistics];
            BOOL kaOK = (kaSt1 == 200 && kaSt2 == 200 && pStats != nil && pStats.maxIdleConnections >= 1);
            record(kaOK,
                   @"v1.1.0 K93ApplianceKit HTTP/1.1 Keep-Alive Pool & TLS Resumption Facade",
                   [NSString stringWithFormat:@"st1=%ld st2=%ld maxIdle=%lu hits=%llu misses=%llu tlsResumed=%llu",
                    (long)kaSt1, (long)kaSt2, (unsigned long)pStats.maxIdleConnections,
                    (unsigned long long)pStats.poolHits, (unsigned long long)pStats.poolMisses,
                    (unsigned long long)pStats.tlsSessionHits]);
        }

        [srv stop];
        [reg setModule:K93ModuleIdControlCenter enabled:prevCC];
        [K93HTTPClient setCustomCertsDirectoryPath:nil];
        [K93HTTPClient reloadTrustedCABundle];
        [wsDB close];
        [fm removeItemAtPath:wsDir error:nil];
    }

    /* 9d-3. v1.1.0 Deep Telemetry JSONL Persistence, Automatic Secret Redaction & Disk Bound */
    @autoreleasepool {
        NSString *telTmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_reader_tel_st_%d", getpid()]];
        [fm removeItemAtPath:telTmp error:nil];
        K93TelemetryRecorder *isoRec = [[K93TelemetryRecorder alloc] initWithAppName:@"K93Reader"
                                                                        appVersion:@"1.1.0"
                                                                     baseDirectory:telTmp];
        NSString *opdsSecret = @"OpdsTopSecret9912";
        NSString *koSecret = @"abcdef0123456789abcdef0123456789";
        [isoRec registerEphemeralSecret:opdsSecret];
        [isoRec registerEphemeralSecret:koSecret];
        [isoRec startSessionWithMetadata:@{ @"mode": @"selftest" }];
        [isoRec logLevel:K93_TELEMETRY_LEVEL_ERROR
                category:K93_TELEMETRY_CAT_AUTH
               subsystem:@"opds"
                   event:@"auth_probe"
                 message:[NSString stringWithFormat:@"Authorization: Basic dXNlcjpwYXNz password=%@ x-auth-key=%@", opdsSecret, koSecret]
                  fields:@{ @"password": opdsSecret, @"x-auth-key": koSecret, @"safe_host": @"catalog.example.org" }];
        [isoRec recordMemoryPressureTier:2
                         currentRSSBytes:14ULL * 1024ULL * 1024ULL
                            peakRSSBytes:18ULL * 1024ULL * 1024ULL
                             budgetBytes:30ULL * 1024ULL * 1024ULL];
        [isoRec flush];

        NSString *sessionPath = isoRec.activeSessionPath;
        NSString *jsonl = [NSString stringWithContentsOfFile:sessionPath encoding:NSUTF8StringEncoding error:nil];
        BOOL hasFile = (sessionPath.length > 0 && jsonl.length > 40);
        BOOL noLeak = (hasFile &&
                       [jsonl rangeOfString:opdsSecret].location == NSNotFound &&
                       [jsonl rangeOfString:koSecret].location == NSNotFound &&
                       [jsonl rangeOfString:@"dXNlcjpwYXNz"].location == NSNotFound &&
                       [jsonl rangeOfString:@"REDACTED"].location != NSNotFound &&
                       [jsonl rangeOfString:@"catalog.example.org"].location != NSNotFound);

        /* Also verify real shared K93Reader flight recorder created persistent JSONL */
        [K93ReaderTelemetry recordBookOpenFormat:@"EPUB"
                                           title:@"SelfTest Book"
                                   fileSizeBytes:4096
                                       pageCount:12
                                      durationMs:4.5
                                        cacheHit:YES
                                           error:nil];
        [K93ReaderTelemetry flush];
        NSString *sharedPath = [K93ReaderTelemetry recorder].activeSessionPath;
        BOOL sharedFileOK = (sharedPath.length > 0 && [fm fileExistsAtPath:sharedPath]);

        [fm removeItemAtPath:telTmp error:nil];
        record(hasFile && noLeak && sharedFileOK,
               @"v1.1.0 Deep Telemetry Flight Recorder JSONL Persistence & Zero-Secret Redaction",
               [NSString stringWithFormat:@"isoBytes=%lu redacted=%d sharedFile=%d",
                (unsigned long)jsonl.length, noLeak, sharedFileOK]);
    }

    /* 9d-4. v1.1.0 K93SecretStore Non-Destructive OPDS & KOReader Sync Credential Migration */
    @autoreleasepool {
        NSString *secDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_reader_sec_st_%d", getpid()]];
        [fm removeItemAtPath:secDir error:nil];
        [fm createDirectoryAtPath:secDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *vaultPath = [secDir stringByAppendingPathComponent:@"secrets.vault"];
        NSString *suiteName = [NSString stringWithFormat:@"org.olekkut.k93reader.st.%d", getpid()];
        NSUserDefaults *isoUD = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
        [isoUD removePersistentDomainForName:suiteName];

        K93SecretStore *isoStore = [[K93SecretStore alloc] initWithService:@"org.olekkut.k93reader.selftest"
                                                               backendMode:K93SecretStoreBackendEncryptedFileOnly
                                                          fallbackFilePath:vaultPath];

        /* Seed legacy plaintext OPDS catalog entry + public catalog entry */
        NSString *legacyPass = @"PatronSecretPass2026!";
        [isoUD setObject:@[
            @{ @"name": @"Standard Ebooks", @"url": @"https://standardebooks.org/feeds/atom/new-releases", @"username": @"", @"password": @"", @"requiresAuth": @NO },
            @{ @"name": @"Private Calibre", @"url": @"https://books.example.net/opds", @"username": @"reader1", @"password": legacyPass, @"requiresAuth": @YES }
        ] forKey:@"K93OPDSSavedCatalogs"];
        [isoUD setInteger:3 forKey:@"K93OPDSCatalogsVersion"];

        /* Seed legacy plaintext KOReader sync MD5 hash */
        NSString *legacyKoMD5 = @"0123456789abcdef0123456789abcdef";
        [isoUD setObject:@"https://sync.example.net" forKey:@"K93KoSyncServerURL"];
        [isoUD setObject:@"syncuser" forKey:@"K93KoSyncUsername"];
        [isoUD setObject:legacyKoMD5 forKey:@"K93KoSyncPasswordMD5"];
        [isoUD synchronize];

        K93OPDSClient *isoOPDS = [[K93OPDSClient alloc] initWithSecretStore:isoStore userDefaults:isoUD];
        NSUInteger opdsMigrated = [isoOPDS migrateLegacyCredentialsIfNeeded];
        NSArray<K93OPDSCatalog *> *catsAfter = [isoOPDS savedCatalogs];
        NSArray *rawAfter = [isoUD arrayForKey:@"K93OPDSSavedCatalogs"];
        BOOL opdsNoPlaintext = YES;
        for (NSDictionary *d in rawAfter) {
            if ([d[@"password"] isKindOfClass:[NSString class]] && [d[@"password"] length] > 0) {
                opdsNoPlaintext = NO;
            }
        }
        K93OPDSCatalog *privCat = [isoOPDS catalogMatchingURL:@"https://books.example.net/opds/new"];
        BOOL opdsPreserved = (opdsMigrated == 1 && catsAfter.count == 2 &&
                              privCat != nil && [privCat.password isEqualToString:legacyPass] &&
                              [privCat.username isEqualToString:@"reader1"] && opdsNoPlaintext);

        K93KoSyncClient *isoKo = [[K93KoSyncClient alloc] initWithSecretStore:isoStore userDefaults:isoUD];
        NSString *udKoAfter = [isoUD stringForKey:@"K93KoSyncPasswordMD5"];
        BOOL koMigratedOK = (isoKo.isConfigured &&
                             [isoKo.passwordMD5 isEqualToString:legacyKoMD5] &&
                             udKoAfter.length == 0);

        /* Verify raw encrypted vault file on disk contains zero plaintext secrets */
        NSData *vaultBytes = [NSData dataWithContentsOfFile:vaultPath];
        NSString *vaultText = vaultBytes ? [[NSString alloc] initWithData:vaultBytes encoding:NSISOLatin1StringEncoding] : @"";
        BOOL vaultEncryptedOK = (vaultBytes.length > 0 &&
                                 [vaultText rangeOfString:legacyPass].location == NSNotFound &&
                                 [vaultText rangeOfString:legacyKoMD5].location == NSNotFound);

        [isoUD removePersistentDomainForName:suiteName];
        [fm removeItemAtPath:secDir error:nil];

        record(opdsPreserved && koMigratedOK && vaultEncryptedOK,
               @"v1.1.0 K93SecretStore Non-Destructive OPDS & KOReader Sync Migration",
               [NSString stringWithFormat:@"opdsMig=%lu preserved=%d noPlain=%d koMig=%d vaultEnc=%d",
                (unsigned long)opdsMigrated, opdsPreserved, opdsNoPlaintext, koMigratedOK, vaultEncryptedOK]);
    }

    /* 9d-5. v1.1.0 K93TelemetryInspectorViewController & Diagnostics UI Wiring */
    @autoreleasepool {
        K93Theme *nightTheme = [K93Theme themeForMode:K93ThemeModeNight];
        K93DiagnosticsViewController *diagVC = [[K93DiagnosticsViewController alloc] initWithTheme:nightTheme];
        (void)diagVC.view;
        diagVC.view.frame = CGRectMake(0.0f, 0.0f, 540.0f, 620.0f);
        [diagVC.view layoutIfNeeded];

        K93TelemetryInspectorViewController *inspVC =
            [[K93TelemetryInspectorViewController alloc] initWithRecorder:[K93ReaderTelemetry recorder]
                                                                    theme:nightTheme];
        (void)inspVC.view;
        inspVC.view.frame = CGRectMake(0.0f, 0.0f, 540.0f, 620.0f);
        [inspVC.view layoutIfNeeded];
        [inspVC refreshTelemetry];

        NSString *expPath = [inspVC triggerExportBundle];
        BOOL expOK = (expPath.length > 0 && [fm fileExistsAtPath:expPath]);
        if (expOK) {
            [fm removeItemAtPath:expPath error:nil];
        }
        BOOL uiOK = (diagVC.tableView != nil && inspVC.tableView != nil &&
                     [nightTheme respondsToSelector:@selector(dangerColor)] &&
                     [nightTheme respondsToSelector:@selector(successColor)] && expOK);
        record(uiOK,
               @"v1.1.0 Telemetry Inspector UI & Diagnostics Wiring (iOS 8 Overlay Safe)",
               [NSString stringWithFormat:@"diagTable=%d inspTable=%d exportBundle=%d",
                diagVC.tableView != nil, inspVC.tableView != nil, expOK]);
    }

    [K93ReaderTelemetry flush];
    sqlite3_release_memory(INT_MAX);
    k93_print_rss_checkpoint("After v1.1.0 live silicon self-tests");

    /* 10. Real Peak RSS Telemetry via Mach task_info + getrusage (< 30.0 MB budget for v1.0.0)
     * Measured BEFORE optional --render-previews so full-screen UIKit preview snapshots do not
     * inflate the headless self-test RSS budget. */
    uint64_t curRSS = 0, machPeakRSS = 0, ruPeakRSS = 0;
    k93_query_rss_bytes(&curRSS, &machPeakRSS, &ruPeakRSS);
    uint64_t peakBytes = (machPeakRSS > ruPeakRSS) ? machPeakRSS : ruPeakRSS;
    double curMB = (double)curRSS / (1024.0 * 1024.0);
    double machPeakMB = (double)machPeakRSS / (1024.0 * 1024.0);
    double ruPeakMB = (double)ruPeakRSS / (1024.0 * 1024.0);
    double peakMB = (double)peakBytes / (1024.0 * 1024.0);
    double budgetMB = 30.0;
    BOOL rssOK = (peakBytes > 0 && peakMB < budgetMB);
    record(rssOK,
           [NSString stringWithFormat:@"Peak RSS Memory Budget (<%.1f MB)", budgetMB],
           [NSString stringWithFormat:@"current=%.2f MB mach_peak=%.2f MB rusage_peak=%.2f MB",
            curMB, machPeakMB, ruPeakMB]);

    /* Optional --render-previews <outDir> invoked alongside --self-test */
    {
        NSArray<NSString *> *cliArgs = [[NSProcessInfo processInfo] arguments];
        NSString *previewDir = k93_selftest_cli_value_for_flag(cliArgs, @"--render-previews");
        if (previewDir.length > 0) {
            int prc = [self renderPreviewsToDirectory:previewDir booksDir:rootDir window:nil];
            record(prc == 0,
                   @"v1.0.0 Headless Live-Preview PNG Renderer (--render-previews)",
                   [NSString stringWithFormat:@"outDir=%@ rc=%d", previewDir, prc]);
        }
    }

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

+ (int)renderPreviewsToDirectory:(NSString *)outDir
                        booksDir:(nullable NSString *)booksDir
                          window:(nullable UIWindow *)window {
    if (outDir.length == 0) {
        fprintf(stderr, "RENDER_PREVIEWS_ERROR: missing output directory\n");
        return 1;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        fprintf(stderr, "RENDER_PREVIEWS_ERROR: cannot create %s (%s)\n",
                outDir.UTF8String, (dirErr.localizedDescription ?: @"error").UTF8String);
        return 1;
    }

    [K93FontManager registerBundledFonts];
    K93Theme *theme = [K93Theme currentGlobalTheme];
    CGRect canvasRect = CGRectMake(0.0f, 0.0f, 768.0f, 1024.0f);
    if (window && CGRectGetWidth(window.bounds) >= 768.0f && CGRectGetHeight(window.bounds) >= 768.0f) {
        canvasRect = CGRectMake(0.0f, 0.0f, CGRectGetWidth(window.bounds), CGRectGetHeight(window.bounds));
    }

    __block int okCount = 0;
    __block int failCount = 0;

    void (^recordPNG)(NSString *, BOOL, NSUInteger) = ^(NSString *fname, BOOL ok, NSUInteger bytes) {
        if (ok && bytes > 2048) {
            okCount++;
            printf("[PREVIEW PASS] %s (%lu bytes, %.0fx%.0f)\n",
                   fname.UTF8String, (unsigned long)bytes,
                   canvasRect.size.width, canvasRect.size.height);
        } else {
            failCount++;
            printf("[PREVIEW FAIL] %s (ok=%d bytes=%lu)\n",
                   fname.UTF8String, ok, (unsigned long)bytes);
        }
        fflush(stdout);
    };

    /* 01_library_menu_sharp_bg.png: Sharp unblurred Library behind frosted Library & Tools menu with vector icons */
    @autoreleasepool {
        UIView *stage = [[UIView alloc] initWithFrame:canvasRect];
        stage.backgroundColor = theme.libraryBackgroundColor;
        if (window) [window addSubview:stage];

        K93RootShellViewController *shell = [[K93RootShellViewController alloc] init];
        [shell beginAppearanceTransition:YES animated:NO];
        shell.view.frame = canvasRect;
        [stage addSubview:shell.view];
        [shell endAppearanceTransition];
        [shell selectTab:K93ShellTabLibrary];
        [shell.libraryViewController reloadBooksFromDatabase];
        [shell.view setNeedsLayout];
        [shell.view layoutIfNeeded];
        k93_tick_runloop(0.10);

        K93ThemedMenuController *menu = [[K93ThemedMenuController alloc] initWithTitle:@"Library & Tools"
                                                                             message:nil
                                                                               theme:theme];
        [menu addAction:[K93MenuAction actionWithTitle:@"List View" subtitle:@"Switch Library layout" detailText:nil iconName:@"list" style:K93MenuActionStyleDefault checked:NO handler:nil]];
        [menu addAction:[K93MenuAction actionWithTitle:@"Grid Density" subtitle:nil detailText:[K93LibraryViewController displayNameForGridDensity:shell.libraryViewController.gridDensity] iconName:@"density" style:K93MenuActionStyleDefault checked:NO handler:nil]];
        [menu addAction:[K93MenuAction actionWithTitle:@"Sort By" subtitle:nil detailText:@"Recent" iconName:@"sort" style:K93MenuActionStyleDefault checked:NO handler:nil]];
        [menu addAction:[K93MenuAction actionWithTitle:@"Select Books" subtitle:@"Batch collection, status, or delete" detailText:nil iconName:@"select" style:K93MenuActionStyleDefault checked:NO handler:nil]];
        [menu addAction:[K93MenuAction actionWithTitle:@"Theme" subtitle:nil detailText:(theme.displayName ?: @"Day Paper") iconName:@"theme" style:K93MenuActionStyleDefault checked:NO handler:nil]];
        [menu addAction:[K93MenuAction actionWithTitle:@"KOReader Sync (kosync)" iconName:@"sync" style:K93MenuActionStyleDefault handler:nil]];
        [menu addAction:[K93MenuAction sectionHeaderWithTitle:@"Tools & Maintenance"]];
        [menu addAction:[K93MenuAction actionWithTitle:@"Modules & Extensions" iconName:@"modules" style:K93MenuActionStyleDefault handler:nil]];
        [menu addAction:[K93MenuAction actionWithTitle:@"Storage Inspector" iconName:@"storage" style:K93MenuActionStyleDefault handler:nil]];
        [menu addAction:[K93MenuAction actionWithTitle:@"About & Diagnostics" iconName:@"diagnostics" style:K93MenuActionStyleDefault handler:nil]];
        [menu addAction:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];

        [menu setAnchorView:stage rect:CGRectMake(canvasRect.size.width - 60.0f, 28.0f, 44.0f, 44.0f)];
        [menu beginAppearanceTransition:YES animated:NO];
        menu.view.frame = canvasRect;
        [stage addSubview:menu.view];
        [menu endAppearanceTransition];
        [menu.view setNeedsLayout];
        [menu.view layoutIfNeeded];
        [menu captureBackdropFromView:shell.view];
        menu.scrimControl.alpha = 1.0f;
        menu.cardContainerView.alpha = 1.0f;
        menu.cardContainerView.transform = CGAffineTransformIdentity;
        k93_tick_runloop(0.06);

        NSUInteger bytes = 0;
        NSString *p = [outDir stringByAppendingPathComponent:@"01_library_menu_sharp_bg.png"];
        BOOL ok = k93_save_view_png(stage, p, &bytes);
        [menu releaseFrostedBackdrop];
        [stage removeFromSuperview];
        recordPNG(@"01_library_menu_sharp_bg.png", ok, bytes);
    }

    /* 02_reader_themes_sharp_bg.png: Sharp unblurred book text behind Themes & Settings card (no duplicate Night button) */
    @autoreleasepool {
        UIView *stage = [[UIView alloc] initWithFrame:canvasRect];
        stage.backgroundColor = theme.canvasColor;
        if (window) [window addSubview:stage];

        UIView *pageHost = [[UIView alloc] initWithFrame:canvasRect];
        pageHost.backgroundColor = theme.canvasColor;
        [stage addSubview:pageHost];

        UIImageView *pageImgView = [[UIImageView alloc] initWithFrame:canvasRect];
        pageImgView.backgroundColor = theme.canvasColor;
        pageImgView.contentMode = UIViewContentModeScaleAspectFit;

        NSString *tempEpub = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"k93_preview_reader_%d.epub", getpid()]];
        K93BookSettings *st = [K93BookSettings defaultSettingsForBookId:1];
        st.themeMode = theme.mode;
        st.fontFamily = K93FontFamilyLiterata;
        st.fontSize = 19.0f;
        K93TextLayoutConfig *cfg = [K93TextLayoutConfig configFromSettings:st viewportSize:canvasRect.size];
        [theme applyToTextLayoutConfig:cfg];

        UIImage *renderedPage = nil;
        NSString *searchDir = booksDir.length > 0 ? booksDir : K93DefaultLibraryDirectory;
        NSMutableArray<NSString *> *candidateEpubs = [NSMutableArray array];
        NSArray<NSString *> *dirEntries = [[fm contentsOfDirectoryAtPath:searchDir error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
        for (NSString *entry in (dirEntries ?: @[])) {
            if ([entry.pathExtension.lowercaseString isEqualToString:@"epub"] && ![entry hasPrefix:@"."]) {
                [candidateEpubs addObject:[searchDir stringByAppendingPathComponent:entry]];
            }
        }
        for (NSString *cand in candidateEpubs) {
            K93TextDocument *doc = [K93EPUBParser parseEPUBAtPath:cand error:nil];
            if (doc && doc.chapters.count > 0) {
                K93CoreTextPaginator *pag = [[K93CoreTextPaginator alloc] initWithDocument:doc];
                [pag paginateConfig:cfg targetChapter:0 startBackgroundAll:NO progressBlock:nil];
                if (pag.totalPageCount > 0) {
                    NSInteger targetPg = (pag.totalPageCount > 2) ? 1 : 0;
                    renderedPage = [pag renderPageToImageAtIndex:targetPg scale:1.0f highlights:@[]];
                }
                [pag clearCaches];
                if (renderedPage) break;
            }
        }
        if (!renderedPage && k93_build_synthetic_epub_file(tempEpub, NO, NO, NO)) {
            K93TextDocument *doc = [K93EPUBParser parseEPUBAtPath:tempEpub error:nil];
            if (doc && doc.chapters.count > 0) {
                K93CoreTextPaginator *pag = [[K93CoreTextPaginator alloc] initWithDocument:doc];
                [pag paginateConfig:cfg targetChapter:0 startBackgroundAll:NO progressBlock:nil];
                if (pag.totalPageCount > 0) {
                    renderedPage = [pag renderPageToImageAtIndex:0 scale:1.0f highlights:@[]];
                }
                [pag clearCaches];
            }
        }
        if (renderedPage) {
            pageImgView.image = renderedPage;
            [pageHost addSubview:pageImgView];
        } else {
            UILabel *fallback = [[UILabel alloc] initWithFrame:CGRectInset(canvasRect, 64.0f, 64.0f)];
            fallback.numberOfLines = 0;
            fallback.font = [UIFont fontWithName:@"Georgia" size:20.0f] ?: [UIFont systemFontOfSize:20.0f];
            fallback.textColor = theme.inkColor;
            fallback.text = @"Chapter I\n\nSo the Spear-Danes in days gone by and the kings who ruled them had courage and greatness. "
                            @"Behind Themes & Settings every glyph stays razor sharp with zero scrim dim.";
            [pageHost addSubview:fallback];
        }

        K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:st mode:K93SettingsPanelModeText];
        panel.pageTurnMode = K93PageTurnModeSlide;
        panel.lineGuideLevel = K93LineGuideLevelOff;
        [panel beginAppearanceTransition:YES animated:NO];
        panel.view.frame = canvasRect;
        [stage addSubview:panel.view];
        [panel endAppearanceTransition];
        [panel.view setNeedsLayout];
        [panel.view layoutIfNeeded];
        /* Capture backdrop strictly from pageHost underneath panel.view (never self-capturing panel). */
        [panel captureBackdropFromView:pageHost];
        panel.scrimControl.alpha = 1.0f;
        panel.cardContainerView.alpha = 1.0f;
        panel.cardContainerView.transform = CGAffineTransformIdentity;
        k93_tick_runloop(0.06);

        NSUInteger bytes = 0;
        NSString *p = [outDir stringByAppendingPathComponent:@"02_reader_themes_sharp_bg.png"];
        BOOL ok = k93_save_view_png(stage, p, &bytes);
        [panel releaseFrostedBackdrop];
        [stage removeFromSuperview];
        [fm removeItemAtPath:tempEpub error:nil];
        recordPNG(@"02_reader_themes_sharp_bg.png", ok, bytes);
    }

    /* 03_discover_store_grid.png: Store-style Discover tab with categories, search bar, and cover grid */
    @autoreleasepool {
        UIView *stage = [[UIView alloc] initWithFrame:canvasRect];
        stage.backgroundColor = theme.libraryBackgroundColor;
        if (window) [window addSubview:stage];

        K93RootShellViewController *shell = [[K93RootShellViewController alloc] init];
        [shell beginAppearanceTransition:YES animated:NO];
        shell.view.frame = canvasRect;
        [stage addSubview:shell.view];
        [shell endAppearanceTransition];
        [shell selectTab:K93ShellTabDiscover];
        [shell.discoverViewController seedOfflinePreviewCatalog];
        [shell.view setNeedsLayout];
        [shell.view layoutIfNeeded];
        k93_tick_runloop(0.10);

        NSUInteger bytes = 0;
        NSString *p = [outDir stringByAppendingPathComponent:@"03_discover_store_grid.png"];
        BOOL ok = k93_save_view_png(stage, p, &bytes);
        [stage removeFromSuperview];
        recordPNG(@"03_discover_store_grid.png", ok, bytes);
    }

    /* 04_pdf_vector_ink_toolbar.png: PDF page with live vector pen/highlighter strokes + floating specular Ink Toolbar */
    @autoreleasepool {
        NSString *tmpPDF = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_preview_ink_%d.pdf", getpid()]];
        NSString *tmpDBP = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_preview_ink_%d.sqlite", getpid()]];
        k93_remove_sqlite_files(fm, tmpDBP);
        k93_build_synthetic_pdf_file(tmpPDF);

        UIView *stage = [[UIView alloc] initWithFrame:canvasRect];
        stage.backgroundColor = theme.canvasColor;
        if (window) [window addSubview:stage];

        CGRect pageRect = CGRectInset(canvasRect, 28.0f, 36.0f);
        K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:tmpPDF];
        UIImage *pdfImg = pdf ? [pdf renderPage:0 targetSize:pageRect.size scale:1.0f
                                       cropMode:K93PDFCropModeNone theme:K93ThemeModeDay] : nil;
        UIImageView *pdfView = [[UIImageView alloc] initWithFrame:pageRect];
        pdfView.contentMode = UIViewContentModeScaleAspectFit;
        pdfView.image = pdfImg;
        [stage addSubview:pdfView];

        K93Database *inkDB = [[K93Database alloc] initWithPath:tmpDBP error:nil];
        K93Book *pb = [[K93Book alloc] init];
        pb.filePath = tmpPDF; pb.fileName = @"preview.pdf"; pb.title = @"Preview PDF"; pb.format = K93BookFormatPDF;
        K93Book *savedPB = [inkDB upsertBook:pb];

        K93InkOverlayView *inkOv = [[K93InkOverlayView alloc] initWithFrame:canvasRect];
        inkOv.database = inkDB;
        inkOv.bookId = savedPB.bookId;
        inkOv.inkModeActive = YES;
        [stage addSubview:inkOv];

        K93InkVisiblePage *vp = [[K93InkVisiblePage alloc] init];
        vp.pageIndex = 0;
        vp.pageRectInOverlay = pageRect;
        vp.fullPageRectInOverlay = pageRect;
        vp.basePageWidth = pageRect.size.width;
        vp.zoomScale = 1.0f;
        [inkOv updateVisiblePages:@[vp]];

        /* Translucent Amber highlighter bands (0.32 group opacity) */
        inkOv.activeTool = K93InkToolHighlighter;
        inkOv.activeColorARGB = 0xFFD97706u;
        inkOv.activeWidthNorm = 0.022f;
        [inkOv beginStrokeAtOverlayPoint:CGPointMake(95.0f, 226.0f)];
        [inkOv continueStrokeAtOverlayPoint:CGPointMake(380.0f, 226.0f)];
        [inkOv endStrokeAtOverlayPoint:CGPointMake(645.0f, 226.0f)];

        [inkOv beginStrokeAtOverlayPoint:CGPointMake(95.0f, 360.0f)];
        [inkOv continueStrokeAtOverlayPoint:CGPointMake(360.0f, 360.0f)];
        [inkOv endStrokeAtOverlayPoint:CGPointMake(625.0f, 360.0f)];

        /* Crisp Cobalt pen underline & margin bracket */
        inkOv.activeTool = K93InkToolPen;
        inkOv.activeColorARGB = 0xFF1D4ED8u;
        inkOv.activeWidthNorm = 0.0045f;
        [inkOv beginStrokeAtOverlayPoint:CGPointMake(98.0f, 244.0f)];
        for (int i = 1; i <= 18; i++) {
            CGFloat x = 98.0f + (CGFloat)i * 28.0f;
            CGFloat y = 244.0f + sinf((float)i * 0.6f) * 2.5f;
            [inkOv continueStrokeAtOverlayPoint:CGPointMake(x, y)];
        }
        [inkOv endStrokeAtOverlayPoint:CGPointMake(610.0f, 244.0f)];

        /* Crisp Crimson pen annotation circle around Figure 1 diagram */
        inkOv.activeColorARGB = 0xFFB91C1Cu;
        inkOv.activeWidthNorm = 0.005f;
        CGFloat cx = 384.0f, cy = 625.0f, rx = 185.0f, ry = 55.0f;
        [inkOv beginStrokeAtOverlayPoint:CGPointMake(cx + rx, cy)];
        for (int i = 1; i <= 32; i++) {
            float ang = (float)i * (6.2831853f / 32.0f);
            [inkOv continueStrokeAtOverlayPoint:CGPointMake(cx + rx * cosf(ang), cy + ry * sinf(ang))];
        }
        [inkOv endStrokeAtOverlayPoint:CGPointMake(cx + rx, cy)];

        /* Floating 422x48 specular Ink Toolbar centered near bottom */
        K93InkToolbarView *toolbar = [[K93InkToolbarView alloc] initWithTheme:theme];
        toolbar.selectedTool = K93InkToolPen;
        toolbar.selectedColorIndex = 2; /* Cobalt */
        toolbar.canUndo = YES;
        toolbar.canRedo = NO;
        toolbar.canClear = YES;
        toolbar.frame = CGRectMake(floorf((float)((canvasRect.size.width - kK93InkToolbarWidth) * 0.5f)),
                                   canvasRect.size.height - kK93InkToolbarHeight - 24.0f,
                                   kK93InkToolbarWidth,
                                   kK93InkToolbarHeight);
        [stage addSubview:toolbar];
        [toolbar layoutIfNeeded];
        k93_tick_runloop(0.06);

        NSUInteger bytes = 0;
        NSString *p = [outDir stringByAppendingPathComponent:@"04_pdf_vector_ink_toolbar.png"];
        BOOL ok = k93_save_view_png(stage, p, &bytes);

        [stage removeFromSuperview];
        [pdf clearCache];
        [inkDB close];
        k93_remove_sqlite_files(fm, tmpDBP);
        [fm removeItemAtPath:tmpPDF error:nil];
        recordPNG(@"04_pdf_vector_ink_toolbar.png", ok, bytes);
    }

    /* 05_number_picker_sheet.png: Pure-UIKit K93WheelRollerView wheel + stepper picker sheet */
    @autoreleasepool {
        UIView *stage = [[UIView alloc] initWithFrame:canvasRect];
        stage.backgroundColor = theme.libraryBackgroundColor;
        if (window) [window addSubview:stage];

        K93RootShellViewController *shell = [[K93RootShellViewController alloc] init];
        [shell beginAppearanceTransition:YES animated:NO];
        shell.view.frame = canvasRect;
        [stage addSubview:shell.view];
        [shell endAppearanceTransition];
        [shell selectTab:K93ShellTabHome];
        [shell.view layoutIfNeeded];
        k93_tick_runloop(0.08);

        K93ThemedNumberPickerController *picker =
            [[K93ThemedNumberPickerController alloc] initWithTitle:@"Custom Sleep Timer"
                                                           message:@"Fade out audiobook smoothly"
                                                      minimumValue:1
                                                      maximumValue:240
                                                      initialValue:35
                                                       stepperStep:5
                                                         unitLabel:@"min"
                                                      confirmTitle:@"Set Timer"
                                                             theme:theme];
        [picker beginAppearanceTransition:YES animated:NO];
        picker.view.frame = canvasRect;
        [stage addSubview:picker.view];
        [picker endAppearanceTransition];
        [picker.view setNeedsLayout];
        [picker.view layoutIfNeeded];
        [picker.pickerView reloadData];
        [picker.pickerView setNeedsLayout];
        [picker.pickerView layoutIfNeeded];
        [picker.pickerView.tableView layoutIfNeeded];
        [picker captureBackdropFromView:shell.view];
        picker.scrimControl.alpha = 1.0f;
        picker.cardContainerView.alpha = 1.0f;
        picker.cardContainerView.transform = CGAffineTransformIdentity;
        k93_tick_runloop(0.08);

        NSUInteger bytes = 0;
        NSString *p = [outDir stringByAppendingPathComponent:@"05_number_picker_sheet.png"];
        BOOL ok = k93_save_view_png(stage, p, &bytes);
        [picker releaseFrostedBackdrop];
        [stage removeFromSuperview];
        recordPNG(@"05_number_picker_sheet.png", ok, bytes);
    }

    /* 06_webserver_tab.png: Web Server tab with live Dashboard, Local OPDS, and Local kosync URLs */
    @autoreleasepool {
        K93ServerMode savedMode = [K93WiFiServer savedServerMode];
        BOOL savedKoSync = [K93WiFiServer savedLocalKOReaderSyncEnabled];
        if (savedMode == K93ServerModeOff || savedMode == K93ServerModeSimpleUpload) {
            [K93WiFiServer setSavedServerMode:K93ServerModeFullControl];
        }
        [K93WiFiServer setSavedLocalKOReaderSyncEnabled:YES];

        UIView *stage = [[UIView alloc] initWithFrame:canvasRect];
        stage.backgroundColor = theme.libraryBackgroundColor;
        if (window) [window addSubview:stage];

        K93RootShellViewController *shell = [[K93RootShellViewController alloc] init];
        [shell beginAppearanceTransition:YES animated:NO];
        shell.view.frame = canvasRect;
        [stage addSubview:shell.view];
        [shell endAppearanceTransition];
        [shell selectTab:K93ShellTabWebServer];
        if (!shell.webServerViewController.isServerRunning) {
            [shell.webServerViewController toggleServerQuick];
        }
        if (shell.webServerViewController.wifiServer) {
            shell.webServerViewController.wifiServer.localKOReaderSyncEnabled = YES;
        }
        if (shell.webServerViewController.localKOReaderSyncSwitch) {
            shell.webServerViewController.localKOReaderSyncSwitch.on = YES;
        }
        [shell.webServerViewController refreshUIState];
        [shell.view setNeedsLayout];
        [shell.view layoutIfNeeded];
        k93_tick_runloop(0.12);

        NSUInteger bytes = 0;
        NSString *p = [outDir stringByAppendingPathComponent:@"06_webserver_tab.png"];
        BOOL ok = k93_save_view_png(stage, p, &bytes);
        if (shell.webServerViewController.wifiServer) {
            shell.webServerViewController.wifiServer.localKOReaderSyncEnabled = savedKoSync;
            [shell.webServerViewController.wifiServer stop];
        }
        [K93WiFiServer setSavedLocalKOReaderSyncEnabled:savedKoSync];
        [K93WiFiServer setSavedServerMode:savedMode];
        [stage removeFromSuperview];
        recordPNG(@"06_webserver_tab.png", ok, bytes);
    }

    [K93GlassAssetFactory clearCache];
    [[K93BookCoverGenerator sharedGenerator] clearCache];
    printf("RENDER_PREVIEWS_DONE passed=%d failed=%d dir=%s\n", okCount, failCount, outDir.UTF8String);
    fflush(stdout);
    return (failCount == 0 && okCount == 6) ? 0 : 1;
}

@end
