#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <MobileCoreServices/MobileCoreServices.h>
#include <sqlite3.h>
#include <zlib.h>
#include <stdio.h>
#include <string.h>

#if HAVE_MBEDTLS
#include <psa/crypto.h>
#include <mbedtls/ssl.h>
#include <mbedtls/entropy.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/x509_crt.h>
#include <mbedtls/version.h>
#include "k93_ca_bundle.h"
#endif

static int test_coretext(void) {
    CTFontRef font = CTFontCreateWithName(CFSTR("Georgia"), 16.0, NULL);
    if (!font) {
        font = CTFontCreateWithName(CFSTR("Helvetica"), 16.0, NULL);
    }
    if (!font) {
        fprintf(stderr, "FAIL: CTFontCreateWithName returned NULL\n");
        return 1;
    }

    NSString *psName = CFBridgingRelease(CTFontCopyPostScriptName(font));
    NSString *sample = @"K93Reader Gate 0 smoke: za\u017c\u00f3\u0142\u0107 g\u0119\u015bl\u0105 ja\u017a\u0144";
    CFMutableAttributedStringRef attrStr = CFAttributedStringCreateMutable(kCFAllocatorDefault, 0);
    CFAttributedStringReplaceString(attrStr, CFRangeMake(0, 0), (__bridge CFStringRef)sample);
    CFAttributedStringSetAttribute(attrStr, CFRangeMake(0, (CFIndex)[sample length]), kCTFontAttributeName, font);

    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString(attrStr);
    if (!framesetter) {
        fprintf(stderr, "FAIL: CTFramesetterCreateWithAttributedString returned NULL\n");
        CFRelease(attrStr);
        CFRelease(font);
        return 1;
    }

    CGMutablePathRef path = CGPathCreateMutable();
    CGPathAddRect(path, NULL, CGRectMake(0, 0, 240, 120));
    CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, NULL);
    CFArrayRef lines = CTFrameGetLines(frame);
    CFIndex lineCount = lines ? CFArrayGetCount(lines) : 0;

    printf("OK CoreText: font=%s lines=%ld\n",
           psName ? [psName UTF8String] : "(null)",
           (long)lineCount);

    CFRelease(frame);
    CGPathRelease(path);
    CFRelease(framesetter);
    CFRelease(attrStr);
    CFRelease(font);
    return (lineCount > 0) ? 0 : 1;
}

static int test_cgpdf(void) {
    static const char kMinimalPDF[] =
        "%PDF-1.4\n"
        "1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n"
        "2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n"
        "3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >> endobj\n"
        "xref\n"
        "0 4\n"
        "0000000000 65535 f \n"
        "0000000009 00000 n \n"
        "0000000058 00000 n \n"
        "0000000115 00000 n \n"
        "trailer << /Size 4 /Root 1 0 R >>\n"
        "startxref\n"
        "186\n"
        "%%EOF\n";

    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, kMinimalPDF, sizeof(kMinimalPDF) - 1, NULL);
    if (!provider) {
        fprintf(stderr, "FAIL: CGDataProviderCreateWithData returned NULL\n");
        return 1;
    }
    CGPDFDocumentRef pdf = CGPDFDocumentCreateWithProvider(provider);
    CGDataProviderRelease(provider);
    if (!pdf) {
        fprintf(stderr, "FAIL: CGPDFDocumentCreateWithProvider returned NULL\n");
        return 1;
    }

    size_t pages = CGPDFDocumentGetNumberOfPages(pdf);
    CGPDFPageRef page = CGPDFDocumentGetPage(pdf, 1);
    CGRect box = page ? CGPDFPageGetBoxRect(page, kCGPDFMediaBox) : CGRectZero;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, 64, 64, 8, 64 * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (ctx && page) {
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
        CGContextFillRect(ctx, CGRectMake(0, 0, 64, 64));
        CGContextDrawPDFPage(ctx, page);
    }
    int rendered = (ctx != NULL);
    if (ctx) CGContextRelease(ctx);
    if (cs) CGColorSpaceRelease(cs);
    CGPDFDocumentRelease(pdf);

    printf("OK CGPDF: pages=%zu box=%.0fx%.0f bitmap=%d\n",
           pages, (double)box.size.width, (double)box.size.height, rendered);
    return (pages == 1 && rendered) ? 0 : 1;
}

static int test_sqlite3(void) {
    sqlite3 *db = NULL;
    if (sqlite3_open(":memory:", &db) != SQLITE_OK) {
        fprintf(stderr, "FAIL: sqlite3_open failed\n");
        return 1;
    }
    char *errmsg = NULL;
    int rc = sqlite3_exec(db,
                          "CREATE TABLE books (id INTEGER PRIMARY KEY, title TEXT);"
                          "INSERT INTO books (title) VALUES ('K93Reader Smoke');",
                          NULL, NULL, &errmsg);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "FAIL: sqlite3_exec: %s\n", errmsg ? errmsg : "unknown");
        sqlite3_free(errmsg);
        sqlite3_close(db);
        return 1;
    }

    sqlite3_stmt *stmt = NULL;
    rc = sqlite3_prepare_v2(db, "SELECT title FROM books LIMIT 1;", -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "FAIL: sqlite3_prepare_v2\n");
        sqlite3_close(db);
        return 1;
    }

    int ok = 0;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char *txt = sqlite3_column_text(stmt, 0);
        if (txt && strcmp((const char *)txt, "K93Reader Smoke") == 0) {
            printf("OK SQLite3: version=%s row='%s'\n", sqlite3_libversion(), (const char *)txt);
            ok = 1;
        }
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return ok ? 0 : 1;
}

static int test_zlib(void) {
    const char *src = "K93Reader zlib roundtrip verification payload";
    uLong srcLen = (uLong)strlen(src) + 1;
    Bytef comp[256];
    uLongf compLen = sizeof(comp);
    if (compress2(comp, &compLen, (const Bytef *)src, srcLen, Z_BEST_SPEED) != Z_OK) {
        fprintf(stderr, "FAIL: compress2 failed\n");
        return 1;
    }
    Bytef dst[256];
    uLongf dstLen = sizeof(dst);
    if (uncompress(dst, &dstLen, comp, compLen) != Z_OK) {
        fprintf(stderr, "FAIL: uncompress failed\n");
        return 1;
    }
    int ok = (dstLen == srcLen && memcmp(dst, src, srcLen) == 0);
    printf("OK zlib: version=%s orig=%lu comp=%lu ok=%d\n",
           zlibVersion(), (unsigned long)srcLen, (unsigned long)compLen, ok);
    return ok ? 0 : 1;
}

#if HAVE_MBEDTLS
static int test_mbedtls(void) {
    psa_status_t st = psa_crypto_init();
    if (st != PSA_SUCCESS) {
        fprintf(stderr, "FAIL: psa_crypto_init returned %d\n", (int)st);
        return 1;
    }

    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context drbg;
    mbedtls_x509_crt cacert;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config conf;

    mbedtls_entropy_init(&entropy);
    mbedtls_ctr_drbg_init(&drbg);
    mbedtls_x509_crt_init(&cacert);
    mbedtls_ssl_init(&ssl);
    mbedtls_ssl_config_init(&conf);

    int rc = mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &entropy,
                                   (const unsigned char *)"k93smoke", 8);
    int ca_rc = mbedtls_x509_crt_parse(&cacert,
                                       (const unsigned char *)k93_ca_bundle_pem,
                                       k93_ca_bundle_pem_len);
    int cfg_rc = mbedtls_ssl_config_defaults(&conf,
                                             MBEDTLS_SSL_IS_CLIENT,
                                             MBEDTLS_SSL_TRANSPORT_STREAM,
                                             MBEDTLS_SSL_PRESET_DEFAULT);
    if (cfg_rc == 0) {
        mbedtls_ssl_conf_min_tls_version(&conf, MBEDTLS_SSL_VERSION_TLS1_2);
        mbedtls_ssl_conf_max_tls_version(&conf, MBEDTLS_SSL_VERSION_TLS1_3);
        mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
        mbedtls_ssl_conf_ca_chain(&conf, &cacert, NULL);
        mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &drbg);
        cfg_rc = mbedtls_ssl_setup(&ssl, &conf);
    }

    int ca_count = 0;
    for (mbedtls_x509_crt *c = &cacert; c != NULL && c->raw.len > 0; c = c->next) {
        ca_count++;
    }

    char ver[32] = {0};
    mbedtls_version_get_string_full(ver);
    printf("OK mbedTLS: %s drbg=%d ca_parse_err=%d ca_count=%d ssl_setup=%d (TLS 1.2/1.3)\n",
           ver, rc, ca_rc, ca_count, cfg_rc);

    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&conf);
    mbedtls_x509_crt_free(&cacert);
    mbedtls_ctr_drbg_free(&drbg);
    mbedtls_entropy_free(&entropy);
    return (rc == 0 && ca_rc == 0 && ca_count >= 15 && cfg_rc == 0) ? 0 : 1;
}
#endif

int main(int argc, char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSProcessInfo *pi = [NSProcessInfo processInfo];
        NSString *osVer = [pi operatingSystemVersionString];
        printf("K93Reader Gate 0 Smoke | OS=%s | ptr=%zuB\n",
               [osVer UTF8String], sizeof(void *));

        /* UIKit, QuartzCore, ImageIO, MobileCoreServices symbol resolution */
        UIColor *color = [UIColor colorWithRed:0.1f green:0.2f blue:0.3f alpha:1.0f];
        CFTimeInterval now = CACurrentMediaTime();
        NSArray *imgTypes = CFBridgingRelease(CGImageSourceCopyTypeIdentifiers());
        NSString *utiPDF = (__bridge NSString *)kUTTypePDF;

        printf("OK Frameworks: UIKit=%s QuartzCore=%.3f ImageIO_types=%lu UTI=%s\n",
               color ? "ok" : "fail",
               (double)now,
               (unsigned long)[imgTypes count],
               utiPDF ? [utiPDF UTF8String] : "(null)");

        int fail = 0;
        fail |= test_coretext();
        fail |= test_cgpdf();
        fail |= test_sqlite3();
        fail |= test_zlib();
#if HAVE_MBEDTLS
        fail |= test_mbedtls();
#endif

        if (fail == 0) {
            printf("GATE0_SMOKE_PASS\n");
            return 0;
        }
        fprintf(stderr, "GATE0_SMOKE_FAIL\n");
        return 1;
    }
}
