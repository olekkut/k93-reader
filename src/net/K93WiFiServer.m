#import "K93WiFiServer.h"
#import "K93CenterHTML.h"
#import "K93CenterSecurity.h"
#import "K93ExportFormatter.h"
#import "K93MultipartParser.h"
#import "K93BookModel.h"
#import "K93Database.h"
#import "K93LibraryManager.h"
#import "K93ModuleRegistry.h"
#import "K93OPDSClient.h"
#import "K93KoSyncClient.h"
#import "K93Theme.h"
#import "K93CoreTextPaginator.h"
#import "K93BookCoverGenerator.h"
#import "K93FontManager.h"
#import "K93SFNTValidator.h"
#import "K93StarDictManager.h"
#import "K93HTTPClient.h"
#import "K93ReaderTelemetry.h"
#import "K93KOReaderServer.h"
#import "K93InkCore.h"
#import "K93CBZDocument.h"
#import "K93PDFDocument.h"
#import "K93DjVuDocument.h"
#import "K93AudiobookDocument.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Security/SecRandom.h>
#import <mach/mach.h>
#import <sys/mount.h>
#import <sys/resource.h>

#include "miniz.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#define K93_HTTP_MAX_HEADER_SIZE   16384
#define K93_HTTP_MAX_JSON_BODY     262144
#define K93_HTTP_MAX_RESTORE_BYTES (64LL * 1024LL * 1024LL)
#define K93_HTTP_MAX_FONT_BYTES    (32LL * 1024LL * 1024LL)
#define K93_HTTP_MAX_DICT_BYTES    (256LL * 1024LL * 1024LL)
#define K93_HTTP_MAX_COVER_BYTES   (2LL * 1024LL * 1024LL)
#define K93_HTTP_MAX_CERT_BYTES    ((long long)K93_CA_MAX_PEM_BYTES)
#define K93_HTTP_IO_CHUNK_SIZE     65536
#define K93_MAX_RECENT_UPLOADS     50
#define K93_MAX_SESSION_TOKENS     16
#define K93_BG_TASK_CUTOFF_SEC     150.0

NSString * const K93WiFiServerDidUploadFileNotification = @"K93WiFiServerDidUploadFileNotification";
NSString * const K93WiFiServerDidDeleteFileNotification = @"K93WiFiServerDidDeleteFileNotification";
NSString * const K93WiFiServerStateDidChangeNotification = @"K93WiFiServerStateDidChangeNotification";

NSString * const K93WiFiServerFilenameKey = @"filename";
NSString * const K93WiFiServerFilePathKey = @"filePath";
NSString * const K93WiFiServerBytesKey = @"bytes";
NSString * const K93WiFiServerUploadCountKey = @"uploadCount";
NSString * const K93WiFiServerModeKey = @"serverMode";

NSString * const K93DefaultFontFamilyKey      = @"K93DefaultFontFamily";
NSString * const K93DefaultFontSizeKey        = @"K93DefaultFontSize";
NSString * const K93DefaultLineHeightKey      = @"K93DefaultLineHeight";
NSString * const K93DefaultMarginHorizontalKey = @"K93DefaultMarginHorizontal";
NSString * const K93DefaultMarginVerticalKey  = @"K93DefaultMarginVertical";
NSString * const K93DefaultTextAlignmentKey   = @"K93DefaultTextAlignment";
NSString * const K93DefaultTapZonePresetKey   = @"K93DefaultTapZonePreset";
NSString * const K93DefaultShowProgressBarKey = @"K93TextShowProgressBar";

static NSString * const kK93WiFiErrorDomain     = @"org.olekkut.k93reader.wifi";
static NSString * const kK93ServerModePrefKey   = @"K93ControlCenterServerMode";
static NSString * const kK93PinEnabledPrefKey   = @"K93ControlCenterPinEnabled";
static NSString * const kK93PinCodePrefKey           = @"K93ControlCenterPinCode";
static NSString * const kK93LocalKOReaderSyncPrefKey = @"K93WebServerLocalKOReaderSyncEnabled";
static NSString * const kK93LocalKoSyncUsersPrefKey  = @"K93WebServerLocalKoSyncUsers";

#pragma mark - Low-Level HTTP & Telemetry Helpers

static BOOL k93_send_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, p + sent, len - sent, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) return NO;
        sent += (size_t)n;
    }
    return YES;
}

static NSString *k93_sanitize_disposition_filename(NSString * _Nullable name) {
    NSString *s = (name.length > 0) ? name : @"file";
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\0" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
    s = [s stringByReplacingOccurrencesOfString:@"\\" withString:@"_"];
    const char *utf8 = s.UTF8String;
    if (!utf8 || utf8[0] == '\0') return @"file";
    size_t ulen = strlen(utf8);
    if (ulen > 200) {
        size_t cut = 200;
        while (cut > 0 && (((unsigned char)utf8[cut]) & 0xC0) == 0x80) cut--;
        NSString *trunc = [[NSString alloc] initWithBytes:utf8 length:cut encoding:NSUTF8StringEncoding];
        return (trunc.length > 0) ? trunc : @"file";
    }
    return s;
}

static BOOL k93_is_ascii_digits(NSString * _Nullable s, NSUInteger maxDigits) {
    if (s.length == 0 || s.length > maxDigits) return NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    return YES;
}

static BOOL k93_parse_content_length(NSString * _Nullable clStr, uint64_t *outLen) {
    if (!clStr) return NO;
    NSString *trimmed = [clStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!k93_is_ascii_digits(trimmed, 18)) return NO;
    errno = 0;
    char *endp = NULL;
    unsigned long long val = strtoull(trimmed.UTF8String, &endp, 10);
    if (errno == ERANGE || !endp || *endp != '\0') return NO;
    if (outLen) *outLen = (uint64_t)val;
    return YES;
}

static void k93_send_response_extra(int fd, int statusCode, const char *statusText,
                                    const char *contentType, const char *extraHeaders,
                                    const void *body, size_t bodyLen) {
    char header[1024];
    const char *extra = extraHeaders ? extraHeaders : "";
    int hlen = snprintf(header, sizeof(header),
                        "HTTP/1.1 %d %s\r\n"
                        "Content-Type: %s\r\n"
                        "Content-Length: %zu\r\n"
                        "Connection: close\r\n"
                        "Cache-Control: no-store\r\n"
                        "%s"
                        "\r\n",
                        statusCode, statusText, contentType, bodyLen, extra);
    if (hlen > 0 && (size_t)hlen < sizeof(header)) {
        k93_send_all(fd, header, (size_t)hlen);
    } else if (hlen > 0) {
        size_t allocLen = (size_t)hlen + 1U;
        char *dyn = (char *)malloc(allocLen);
        if (!dyn) return;
        int dlen = snprintf(dyn, allocLen,
                            "HTTP/1.1 %d %s\r\n"
                            "Content-Type: %s\r\n"
                            "Content-Length: %zu\r\n"
                            "Connection: close\r\n"
                            "Cache-Control: no-store\r\n"
                            "%s"
                            "\r\n",
                            statusCode, statusText, contentType, bodyLen, extra);
        if (dlen > 0 && (size_t)dlen < allocLen) {
            k93_send_all(fd, dyn, (size_t)dlen);
        }
        free(dyn);
    }
    if (body && bodyLen > 0) {
        k93_send_all(fd, body, bodyLen);
    }
}

static void k93_send_response(int fd, int statusCode, const char *statusText,
                              const char *contentType, const void *body, size_t bodyLen) {
    k93_send_response_extra(fd, statusCode, statusText, contentType, NULL, body, bodyLen);
}

static void k93_send_json_extra(int fd, int statusCode, const char *statusText,
                                const char *extraHeaders, id jsonObject) {
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:jsonObject options:0 error:&err];
    if (!data) {
        const char *fallback = "{\"ok\":false,\"error\":\"json encode error\"}";
        k93_send_response_extra(fd, 500, "Internal Server Error",
                                "application/json; charset=utf-8", extraHeaders,
                                fallback, strlen(fallback));
        return;
    }
    k93_send_response_extra(fd, statusCode, statusText,
                            "application/json; charset=utf-8", extraHeaders,
                            data.bytes, data.length);
}

static void k93_send_json_obj(int fd, int statusCode, const char *statusText, id jsonObject) {
    k93_send_json_extra(fd, statusCode, statusText, NULL, jsonObject);
}

static void k93_send_error(int fd, int statusCode, const char *statusText, NSString *message) {
    k93_send_json_obj(fd, statusCode, statusText, @{
        @"ok": @NO,
        @"error": message ?: @"error"
    });
}

static BOOL k93_stream_file_fd(int clientFD, NSString *filePath,
                               const char *contentType, NSString *downloadFilename) {
    int fileFD = open(filePath.UTF8String, O_RDONLY);
    if (fileFD < 0) return NO;

    struct stat st;
    if (fstat(fileFD, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fileFD);
        return NO;
    }

    NSString *dispName = k93_sanitize_disposition_filename(downloadFilename);
    char header[1024];
    int hlen = snprintf(header, sizeof(header),
                        "HTTP/1.1 200 OK\r\n"
                        "Content-Type: %s\r\n"
                        "Content-Length: %llu\r\n"
                        "Content-Disposition: attachment; filename=\"%s\"\r\n"
                        "Connection: close\r\n"
                        "Cache-Control: no-store\r\n"
                        "\r\n",
                        contentType,
                        (unsigned long long)st.st_size,
                        dispName.UTF8String);
    if (hlen <= 0 || (size_t)hlen >= sizeof(header) || !k93_send_all(clientFD, header, (size_t)hlen)) {
        close(fileFD);
        return NO;
    }

    uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
    if (ioBuf) {
        for (;;) {
            ssize_t n = read(fileFD, ioBuf, K93_HTTP_IO_CHUNK_SIZE);
            if (n < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (n == 0) break;
            if (!k93_send_all(clientFD, ioBuf, (size_t)n)) break;
        }
        free(ioBuf);
    }
    close(fileFD);
    return YES;
}

static const char *k93_mime_type_for_book(K93BookFormat format, NSString *fileName) {
    switch (format) {
        case K93BookFormatEPUB: return "application/epub+zip";
        case K93BookFormatPDF:  return "application/pdf";
        case K93BookFormatDjVu: return "image/vnd.djvu";
        case K93BookFormatCBZ:  return "application/vnd.comicbook+zip";
        case K93BookFormatFB2:
            if (fileName && [fileName.lowercaseString hasSuffix:@".fb2.zip"]) {
                return "application/zip";
            }
            return "application/x-fictionbook+xml";
        case K93BookFormatMOBI: return "application/x-mobipocket-ebook";
        case K93BookFormatRTF:  return "application/rtf";
        case K93BookFormatHTML: return "text/html; charset=utf-8";
        case K93BookFormatDOCX: return "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
        case K93BookFormatMD:   return "text/markdown; charset=utf-8";
        case K93BookFormatTXT:  return "text/plain; charset=utf-8";
        case K93BookFormatM4B:  return "audio/mp4";
        case K93BookFormatMP3:  return "audio/mpeg";
        default:                return "application/octet-stream";
    }
}

static const char *k93_detect_image_mime(const uint8_t *bytes, size_t len) {
    if (!bytes || len < 4) return "application/octet-stream";
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return "image/jpeg";
    if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) return "image/png";
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return "image/gif";
    if (bytes[0] == 0x42 && bytes[1] == 0x4D) return "image/bmp";
    if (len >= 12 && memcmp(bytes, "RIFF", 4) == 0 && memcmp(bytes + 8, "WEBP", 4) == 0) return "image/webp";
    return "application/octet-stream";
}

/* Parses a single RFC 7233 byte range ("bytes=start-end", "bytes=start-", "bytes=-suffix").
 * Returns 1 if valid range, 0 if no Range header, -1 if invalid/unsatisfiable (416). */
static int k93_parse_http_byte_range(NSString * _Nullable rangeHeader,
                                     uint64_t fileSize,
                                     uint64_t *outStart,
                                     uint64_t *outEnd) {
    if (rangeHeader.length == 0) return 0;
    NSString *trimmed = [rangeHeader stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed.lowercaseString hasPrefix:@"bytes="]) return -1;
    NSString *spec = [trimmed substringFromIndex:6];
    /* Take first range if comma-separated (single range response) */
    NSRange comma = [spec rangeOfString:@","];
    if (comma.location != NSNotFound) {
        spec = [spec substringToIndex:comma.location];
    }
    spec = [spec stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSRange dash = [spec rangeOfString:@"-"];
    if (dash.location == NSNotFound) return -1;
    if (fileSize == 0) return -1;

    NSString *startStr = [spec substringToIndex:dash.location];
    NSString *endStr = [spec substringFromIndex:dash.location + 1];

    if (startStr.length == 0) {
        /* Suffix range: bytes=-N */
        if (!k93_is_ascii_digits(endStr, 20)) return -1;
        errno = 0;
        char *endp = NULL;
        unsigned long long suffix = strtoull(endStr.UTF8String, &endp, 10);
        if (errno == ERANGE || !endp || *endp != '\0' || suffix == 0) return -1;
        uint64_t start = (suffix >= fileSize) ? 0ULL : (fileSize - (uint64_t)suffix);
        if (outStart) *outStart = start;
        if (outEnd) *outEnd = fileSize - 1ULL;
        return 1;
    }

    if (!k93_is_ascii_digits(startStr, 20)) return -1;
    errno = 0;
    char *startEndp = NULL;
    unsigned long long start = strtoull(startStr.UTF8String, &startEndp, 10);
    if (errno == ERANGE || !startEndp || *startEndp != '\0' || (uint64_t)start >= fileSize) return -1;

    uint64_t end = fileSize - 1ULL;
    if (endStr.length > 0) {
        if (!k93_is_ascii_digits(endStr, 20)) return -1;
        errno = 0;
        char *endEndp = NULL;
        unsigned long long parsedEnd = strtoull(endStr.UTF8String, &endEndp, 10);
        if (errno == ERANGE || !endEndp || *endEndp != '\0' || parsedEnd < start) return -1;
        if ((uint64_t)parsedEnd < end) end = (uint64_t)parsedEnd;
    }

    if (outStart) *outStart = (uint64_t)start;
    if (outEnd) *outEnd = end;
    return 1;
}

static BOOL k93_stream_file_range_fd(int clientFD,
                                     NSString *filePath,
                                     const char *contentType,
                                     NSString *inlineFilename,
                                     NSString * _Nullable rangeHeader,
                                     BOOL isHead,
                                     BOOL cachePublic) {
    int fileFD = open(filePath.UTF8String, O_RDONLY);
    if (fileFD < 0) return NO;

    struct stat st;
    if (fstat(fileFD, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fileFD);
        return NO;
    }

    uint64_t fileSize = (st.st_size > 0) ? (uint64_t)st.st_size : 0ULL;
    uint64_t start = 0;
    uint64_t end = (fileSize > 0) ? (fileSize - 1ULL) : 0ULL;
    int rangeRes = k93_parse_http_byte_range(rangeHeader, fileSize, &start, &end);

    if (rangeRes < 0) {
        char hdr416[256];
        int hlen = snprintf(hdr416, sizeof(hdr416),
                            "HTTP/1.1 416 Range Not Satisfiable\r\n"
                            "Content-Range: bytes */%llu\r\n"
                            "Content-Length: 0\r\n"
                            "Connection: close\r\n\r\n",
                            (unsigned long long)fileSize);
        if (hlen > 0) k93_send_all(clientFD, hdr416, (size_t)hlen);
        close(fileFD);
        return YES;
    }

    NSString *cleanName = k93_sanitize_disposition_filename(inlineFilename);
    const char *cacheCtl = cachePublic ? "public, max-age=3600" : "no-store";

    uint64_t contentLen = (fileSize == 0) ? 0ULL : ((rangeRes == 1) ? (end - start + 1ULL) : fileSize);
    char header[1024];
    int hlen = 0;
    if (rangeRes == 1) {
        hlen = snprintf(header, sizeof(header),
                        "HTTP/1.1 206 Partial Content\r\n"
                        "Content-Type: %s\r\n"
                        "Accept-Ranges: bytes\r\n"
                        "Content-Range: bytes %llu-%llu/%llu\r\n"
                        "Content-Length: %llu\r\n"
                        "Content-Disposition: inline; filename=\"%s\"\r\n"
                        "Cache-Control: %s\r\n"
                        "Connection: close\r\n\r\n",
                        contentType,
                        (unsigned long long)start,
                        (unsigned long long)end,
                        (unsigned long long)fileSize,
                        (unsigned long long)contentLen,
                        cleanName.UTF8String,
                        cacheCtl);
    } else {
        hlen = snprintf(header, sizeof(header),
                        "HTTP/1.1 200 OK\r\n"
                        "Content-Type: %s\r\n"
                        "Accept-Ranges: bytes\r\n"
                        "Content-Length: %llu\r\n"
                        "Content-Disposition: inline; filename=\"%s\"\r\n"
                        "Cache-Control: %s\r\n"
                        "Connection: close\r\n\r\n",
                        contentType,
                        (unsigned long long)contentLen,
                        cleanName.UTF8String,
                        cacheCtl);
    }
    if (hlen <= 0 || (size_t)hlen >= sizeof(header) || !k93_send_all(clientFD, header, (size_t)hlen)) {
        close(fileFD);
        return NO;
    }

    if (!isHead && contentLen > 0) {
        if (start > 0 && lseek(fileFD, (off_t)start, SEEK_SET) < 0) {
            close(fileFD);
            return YES;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        if (ioBuf) {
            uint64_t remaining = contentLen;
            while (remaining > 0) {
                size_t want = (remaining > K93_HTTP_IO_CHUNK_SIZE) ? K93_HTTP_IO_CHUNK_SIZE : (size_t)remaining;
                ssize_t n = read(fileFD, ioBuf, want);
                if (n < 0) {
                    if (errno == EINTR) continue;
                    break;
                }
                if (n == 0) break;
                if (!k93_send_all(clientFD, ioBuf, (size_t)n)) break;
                remaining -= (uint64_t)n;
            }
            free(ioBuf);
        }
    }
    close(fileFD);
    return YES;
}

static BOOL k93_const_time_equal(NSString *a, NSString *b) {
    if (!a || !b) return NO;
    NSData *da = [a dataUsingEncoding:NSUTF8StringEncoding];
    NSData *db = [b dataUsingEncoding:NSUTF8StringEncoding];
    if (da.length == 0 || da.length != db.length) return NO;
    const uint8_t *pa = (const uint8_t *)da.bytes;
    const uint8_t *pb = (const uint8_t *)db.bytes;
    uint8_t diff = 0;
    for (NSUInteger i = 0; i < da.length; i++) {
        diff |= (pa[i] ^ pb[i]);
    }
    return (diff == 0);
}

static NSDictionary<NSString *, NSString *> *k93_parse_query_string(NSString *query) {
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    if (query.length == 0) return out;
    NSArray<NSString *> *pairs = [query componentsSeparatedByString:@"&"];
    for (NSString *pair in pairs) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[pair substringToIndex:eq.location] stringByReplacingOccurrencesOfString:@"+" withString:@" "];
        NSString *v = [[pair substringFromIndex:eq.location + 1] stringByReplacingOccurrencesOfString:@"+" withString:@" "];
        k = [k stringByRemovingPercentEncoding] ?: k;
        v = [v stringByRemovingPercentEncoding] ?: v;
        if (k.length > 0) out[k] = v ?: @"";
    }
    return out;
}

static NSString * _Nullable k93_extract_cookie(NSString *cookieHeader, NSString *name) {
    if (cookieHeader.length == 0 || name.length == 0) return nil;
    NSArray<NSString *> *parts = [cookieHeader componentsSeparatedByString:@";"];
    for (NSString *part in parts) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSRange eq = [trimmed rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[trimmed substringToIndex:eq.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([k isEqualToString:name]) {
            return [[trimmed substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }
    }
    return nil;
}

static void k93_query_rss(uint64_t *outCurrent, uint64_t *outPeak) {
    uint64_t cur = 0, peak = 0;
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        cur = (uint64_t)info.resident_size;
        peak = (uint64_t)info.resident_size_max;
    }
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
        uint64_t rPeak = (uint64_t)ru.ru_maxrss;
        if (rPeak > peak) peak = rPeak;
    }
    if (outCurrent) *outCurrent = cur;
    if (outPeak) *outPeak = peak;
}

static void k93_query_fs_space(const char *path, uint64_t *outFree, uint64_t *outTotal) {
    uint64_t freeB = 0, totalB = 0;
    struct statfs st;
    if (path && statfs(path, &st) == 0) {
        freeB = (uint64_t)st.f_bavail * (uint64_t)st.f_bsize;
        totalB = (uint64_t)st.f_blocks * (uint64_t)st.f_bsize;
    }
    if (outFree) *outFree = freeB;
    if (outTotal) *outTotal = totalB;
}

static NSString * _Nullable k93_extract_book_mid_suffix(NSString *path, NSString *suffix) {
    if (![path hasPrefix:@"/api/books/"] || ![path hasSuffix:suffix]) return nil;
    NSUInteger prefixLen = 11;
    NSUInteger suffixLen = suffix.length;
    if (path.length <= prefixLen + suffixLen) return nil;
    return [path substringWithRange:NSMakeRange(prefixLen, path.length - prefixLen - suffixLen)];
}

static BOOL k93_split_book_mid_segment(NSString *path,
                                       NSString *marker,
                                       NSString * _Nullable *outMid,
                                       NSString * _Nullable *outTail) {
    if (![path hasPrefix:@"/api/books/"]) return NO;
    NSRange rng = [path rangeOfString:marker options:NSBackwardsSearch];
    if (rng.location == NSNotFound || rng.location <= 11) return NO;
    NSUInteger tailStart = NSMaxRange(rng);
    if (tailStart >= path.length) return NO;
    if (outMid) *outMid = [path substringWithRange:NSMakeRange(11, rng.location - 11)];
    if (outTail) *outTail = [path substringFromIndex:tailStart];
    return YES;
}

static BOOL k93_is_bounded_digits(NSString *s, NSUInteger maxDigits) {
    return k93_is_ascii_digits(s, maxDigits);
}

static NSString *k93_app_version(void) {
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if ([ver isKindOfClass:[NSString class]] && ver.length > 0) {
        return ver;
    }
    return @"1.1.0";
}

static BOOL k93_is_supported_book_filename(NSString *name) {
    if (name.length == 0 || [name hasPrefix:@"."]) return NO;
    return (K93BookFormatFromPath(name) != K93BookFormatUnknown);
}

static NSString * _Nullable k93_validate_book_url_name(NSString *encodedName) {
    NSString *decoded = [encodedName stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 512) return nil;

    if ([decoded hasPrefix:@"/"] ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@"\0"].location != NSNotFound) {
        return nil;
    }

    NSArray<NSString *> *parts = [decoded componentsSeparatedByString:@"/"];
    if (parts.count == 0 || parts.count > 9) {
        return nil;
    }

    NSMutableArray<NSString *> *cleanParts = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *part in parts) {
        if (part.length == 0 || [part isEqualToString:@"."] || [part isEqualToString:@".."] || [part hasPrefix:@"."]) {
            return nil;
        }
        char sanitized[K93_MULTIPART_MAX_FILENAME];
        if (k93_multipart_sanitize_filename(part.UTF8String, sanitized, sizeof(sanitized)) != K93_MP_OK) {
            return nil;
        }
        NSString *safePart = [NSString stringWithUTF8String:sanitized];
        if (![safePart isEqualToString:part]) {
            return nil;
        }
        [cleanParts addObject:safePart];
    }

    NSString *leaf = cleanParts.lastObject;
    if (!k93_is_supported_book_filename(leaf)) {
        return nil;
    }
    return [cleanParts componentsJoinedByString:@"/"];
}

static NSArray<NSString *> *k93_enumerate_book_relpaths(NSString *rootDir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator<NSString *> *en = [fm enumeratorAtPath:rootDir];
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    NSString *rel = nil;
    while ((rel = [en nextObject]) != nil) {
        NSString *last = rel.lastPathComponent;
        if (last.length == 0 || [last hasPrefix:@"."]) {
            if ([en.fileAttributes[NSFileType] isEqualToString:NSFileTypeDirectory]) {
                [en skipDescendants];
            }
            continue;
        }
        if ([en.fileAttributes[NSFileType] isEqualToString:NSFileTypeRegular] &&
            k93_is_supported_book_filename(last)) {
            [found addObject:rel];
        }
    }
    [found sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    return found;
}

typedef struct {
    NSMutableArray<NSDictionary *> *__unsafe_unretained files;
} k93_upload_ctx_t;

static int k93_on_dict_file_begin(const char *field_name,
                                  const char *sanitized_filename,
                                  const char *content_type,
                                  void *user_data) {
    (void)field_name;
    (void)content_type;
    (void)user_data;
    if (!sanitized_filename || !sanitized_filename[0]) return -1;
    NSString *name = [NSString stringWithUTF8String:sanitized_filename];
    if (![K93WiFiServer sanitizeDictionaryFilename:name]) {
        return -1;
    }
    return 0;
}

static int k93_on_upload_file_end(const char *sanitized_filename,
                                  const char *saved_path,
                                  uint64_t total_bytes,
                                  void *user_data) {
    k93_upload_ctx_t *ctx = (k93_upload_ctx_t *)user_data;
    if (!ctx || !ctx->files) return 0;
    NSString *name = sanitized_filename ? [NSString stringWithUTF8String:sanitized_filename] : @"";
    NSString *path = saved_path ? [NSString stringWithUTF8String:saved_path] : @"";
    [ctx->files addObject:@{
        @"filename": name ?: @"",
        @"path": path ?: @"",
        @"bytes": @(total_bytes)
    }];
    return 0;
}

#pragma mark - K93WiFiServer Implementation

@interface K93WiFiServer () {
    int _listenFD;
    dispatch_queue_t _acceptQueue;
    dispatch_queue_t _clientQueue;
    dispatch_queue_t _statsQueue;
    NSUInteger _uploadedCount;
    uint64_t _uploadedBytes;
    NSMutableArray<NSString *> *_recentUploads;
    K93ServerMode _serverMode;
    BOOL _pinEnabled;
    NSString *_pinCode;
    k93_rate_limiter_t _authRateLimiter;
    NSMutableArray<NSString *> *_sessionTokens;
    BOOL _localKOReaderSyncEnabled;
    K93KoSyncEngine _kosyncEngine;
    dispatch_queue_t _kosyncQueue;
    NSUInteger _activeConnections;
    BOOL _isBackgrounded;
    BOOL _acceptPausedForBackground;
    UIBackgroundTaskIdentifier _bgTaskId;
    dispatch_source_t _bgCutoffTimer;
}
@property (nonatomic, assign, readwrite) uint16_t boundPort;
@property (nonatomic, assign, readwrite, getter=isRunning) BOOL running;
@property (nonatomic, assign) BOOL loopbackOnly;
@end

@implementation K93WiFiServer

#pragma mark - Persisted Preferences & Helpers

+ (K93ServerMode)savedServerMode {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (![ud objectForKey:kK93ServerModePrefKey]) {
        return K93ServerModeOff;
    }
    NSInteger raw = [ud integerForKey:kK93ServerModePrefKey];
    if (raw < K93ServerModeOff || raw > K93ServerModeFullControl) {
        return K93ServerModeOff;
    }
    return (K93ServerMode)raw;
}

+ (void)setSavedServerMode:(K93ServerMode)mode {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:(NSInteger)mode forKey:kK93ServerModePrefKey];
    [ud synchronize];
}

+ (BOOL)savedPinEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kK93PinEnabledPrefKey];
}

+ (void)setSavedPinEnabled:(BOOL)enabled {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:enabled forKey:kK93PinEnabledPrefKey];
    [ud synchronize];
}

+ (NSString *)savedPinCode {
    NSString *pin = [[NSUserDefaults standardUserDefaults] stringForKey:kK93PinCodePrefKey];
    return pin ?: @"";
}

+ (void)setSavedPinCode:(NSString *)pin {
    NSString *clean = [pin stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:clean forKey:kK93PinCodePrefKey];
    [ud synchronize];
}

+ (BOOL)savedLocalKOReaderSyncEnabled {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (![ud objectForKey:kK93LocalKOReaderSyncPrefKey]) {
        return YES;
    }
    return [ud boolForKey:kK93LocalKOReaderSyncPrefKey];
}

+ (void)setSavedLocalKOReaderSyncEnabled:(BOOL)enabled {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:enabled forKey:kK93LocalKOReaderSyncPrefKey];
    [ud synchronize];
}

+ (NSString *)generateRandomPin {
    uint32_t v = arc4random_uniform(10000);
    return [NSString stringWithFormat:@"%04u", (unsigned)v];
}

+ (NSString *)modeIdentifier:(K93ServerMode)mode {
    switch (mode) {
        case K93ServerModeOff:          return @"off";
        case K93ServerModeReadOnly:     return @"readonly";
        case K93ServerModeSimpleUpload: return @"simple";
        case K93ServerModeFullControl:  return @"full";
    }
    return @"off";
}

+ (NSString *)displayNameForMode:(K93ServerMode)mode {
    switch (mode) {
        case K93ServerModeOff:          return @"Off";
        case K93ServerModeReadOnly:     return @"Read-Only";
        case K93ServerModeSimpleUpload: return @"Simple Upload";
        case K93ServerModeFullControl:  return @"Full Control";
    }
    return @"Off";
}

+ (NSString *)shortNameForMode:(K93ServerMode)mode {
    switch (mode) {
        case K93ServerModeOff:          return @"Off";
        case K93ServerModeReadOnly:     return @"Read-Only";
        case K93ServerModeSimpleUpload: return @"Simple";
        case K93ServerModeFullControl:  return @"Full";
    }
    return @"Off";
}

#pragma mark - Lifecycle

- (instancetype)initWithRootDirectory:(NSString *)rootDirectory {
    self = [super init];
    if (self) {
        _rootDirectory = [rootDirectory copy];
        _listenFD = -1;
        _acceptQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.accept", DISPATCH_QUEUE_SERIAL);
        _clientQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.client", DISPATCH_QUEUE_CONCURRENT);
        _statsQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.stats", DISPATCH_QUEUE_SERIAL);
        _kosyncQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.kosync", DISPATCH_QUEUE_SERIAL);
        _recentUploads = [NSMutableArray array];
        _serverMode = K93ServerModeFullControl;
        _pinEnabled = NO;
        _pinCode = @"";
        _localKOReaderSyncEnabled = [K93WiFiServer savedLocalKOReaderSyncEnabled];
        k93_rate_limiter_init(&_authRateLimiter);
        _sessionTokens = [NSMutableArray array];
        k93_kosync_engine_init(&_kosyncEngine);
        NSDictionary *savedKoUsers = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kK93LocalKoSyncUsersPrefKey];
        if ([savedKoUsers isKindOfClass:[NSDictionary class]]) {
            for (id k in savedKoUsers) {
                id v = savedKoUsers[k];
                if ([k isKindOfClass:[NSString class]] && [v isKindOfClass:[NSString class]]) {
                    k93_kosync_engine_add_user(&_kosyncEngine, [(NSString *)k UTF8String], [(NSString *)v UTF8String]);
                }
            }
        }
        _activeConnections = 0;
        _isBackgrounded = NO;
        _acceptPausedForBackground = NO;
        _bgTaskId = UIBackgroundTaskInvalid;
        _bgCutoffTimer = nil;

        if ([NSThread isMainThread]) {
            [UIDevice currentDevice].batteryMonitoringEnabled = YES;
        }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self
               selector:@selector(handleModuleRegistryDidChange:)
                   name:K93ModuleRegistryDidChangeNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleAppDidEnterBackground:)
                   name:UIApplicationDidEnterBackgroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleAppWillEnterForeground:)
                   name:UIApplicationWillEnterForegroundNotification
                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self endBackgroundTaskSafely];
    [self stop];
    k93_kosync_engine_free(&_kosyncEngine);
}

#pragma mark - iOS 8 Background Hygiene (150s Cutoff before 180s Limit)

- (BOOL)hasActiveBackgroundTask {
    __block BOOL active = NO;
    dispatch_sync(_statsQueue, ^{
        active = (self->_bgTaskId != UIBackgroundTaskInvalid);
    });
    return active;
}

- (NSUInteger)activeConnectionCount {
    __block NSUInteger cnt = 0;
    dispatch_sync(_statsQueue, ^{
        cnt = self->_activeConnections;
    });
    return cnt;
}

- (void)cancelBackgroundCutoffTimerLocked {
    if (_bgCutoffTimer) {
        dispatch_source_cancel(_bgCutoffTimer);
        _bgCutoffTimer = nil;
    }
}

- (void)endBackgroundTaskSafely {
    __block UIBackgroundTaskIdentifier tid = UIBackgroundTaskInvalid;
    dispatch_sync(_statsQueue, ^{
        [self cancelBackgroundCutoffTimerLocked];
        tid = self->_bgTaskId;
        self->_bgTaskId = UIBackgroundTaskInvalid;
    });
    if (tid != UIBackgroundTaskInvalid) {
        if ([NSThread isMainThread]) {
            [[UIApplication sharedApplication] endBackgroundTask:tid];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[UIApplication sharedApplication] endBackgroundTask:tid];
            });
        }
    }
}

- (void)handleBackgroundTaskExpired {
    /* Cleanly close listening socket on expiration before iOS 8's 180s hard kill. */
    dispatch_sync(_statsQueue, ^{
        self->_acceptPausedForBackground = NO;
    });
    [self stop];
    [self endBackgroundTaskSafely];
}

- (void)finishBackgroundDrainIfNeeded {
    __block BOOL shouldStop = NO;
    dispatch_sync(_statsQueue, ^{
        if (self->_isBackgrounded &&
            self->_bgTaskId != UIBackgroundTaskInvalid &&
            self->_activeConnections == 0) {
            self->_acceptPausedForBackground = NO;
            shouldStop = YES;
        }
    });
    if (shouldStop) {
        [self stop];
        [self endBackgroundTaskSafely];
    }
}

- (void)handleAppDidEnterBackground:(NSNotification *)note {
    (void)note;
    __block BOOL hasInFlight = NO;
    dispatch_sync(_statsQueue, ^{
        self->_isBackgrounded = YES;
        hasInFlight = (self->_activeConnections > 0);
        if (hasInFlight) {
            self->_acceptPausedForBackground = YES;
        }
    });

    if (!self.running || !hasInFlight) {
        return;
    }

    UIApplication *app = [UIApplication sharedApplication];
    if (!app) {
        [self stop];
        return;
    }

    __weak typeof(self) weakSelf = self;
    UIBackgroundTaskIdentifier tid = [app beginBackgroundTaskWithExpirationHandler:^{
        [weakSelf handleBackgroundTaskExpired];
    }];
    if (tid == UIBackgroundTaskInvalid) {
        [self stop];
        return;
    }

    __block UIBackgroundTaskIdentifier prevTid = UIBackgroundTaskInvalid;
    __block BOOL alreadyDrained = NO;
    dispatch_sync(_statsQueue, ^{
        prevTid = self->_bgTaskId;
        self->_bgTaskId = tid;
        [self cancelBackgroundCutoffTimerLocked];

        if (self->_activeConnections == 0) {
            alreadyDrained = YES;
            self->_acceptPausedForBackground = NO;
        } else {
            dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            if (timer) {
                dispatch_source_set_timer(timer,
                                          dispatch_time(DISPATCH_TIME_NOW, (int64_t)(K93_BG_TASK_CUTOFF_SEC * NSEC_PER_SEC)),
                                          DISPATCH_TIME_FOREVER,
                                          (uint64_t)(1 * NSEC_PER_SEC));
                dispatch_source_set_event_handler(timer, ^{
                    [weakSelf handleBackgroundTaskExpired];
                });
                self->_bgCutoffTimer = timer;
                dispatch_resume(timer);
            }
        }
    });

    if (prevTid != UIBackgroundTaskInvalid) {
        [app endBackgroundTask:prevTid];
    }
    if (alreadyDrained) {
        [self stop];
        [self endBackgroundTaskSafely];
    }
}

- (void)handleAppWillEnterForeground:(NSNotification *)note {
    (void)note;
    dispatch_sync(_statsQueue, ^{
        self->_isBackgrounded = NO;
        self->_acceptPausedForBackground = NO;
    });
    [self endBackgroundTaskSafely];
}

- (void)handleModuleRegistryDidChange:(NSNotification *)note {
    (void)note;
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter]) {
        if (self.running) {
            [self stop];
        }
    }
}

- (K93ServerMode)serverMode {
    __block K93ServerMode mode = K93ServerModeOff;
    dispatch_sync(_statsQueue, ^{
        mode = self->_serverMode;
    });
    return mode;
}

- (void)setServerMode:(K93ServerMode)serverMode {
    dispatch_sync(_statsQueue, ^{
        self->_serverMode = serverMode;
    });
    if (serverMode == K93ServerModeOff && self.running) {
        [self stop];
    } else if (self.running) {
        [self notifyStateChangeOnMain];
    }
}

- (BOOL)isPinEnabled {
    __block BOOL en = NO;
    dispatch_sync(_statsQueue, ^{
        en = self->_pinEnabled;
    });
    return en;
}

- (void)setPinEnabled:(BOOL)pinEnabled {
    dispatch_sync(_statsQueue, ^{
        self->_pinEnabled = pinEnabled;
        [self->_sessionTokens removeAllObjects];
        k93_rate_limiter_reset(&self->_authRateLimiter);
    });
}

- (NSString *)pinCode {
    __block NSString *code = @"";
    dispatch_sync(_statsQueue, ^{
        code = [self->_pinCode copy] ?: @"";
    });
    return code;
}

- (void)setPinCode:(NSString *)pinCode {
    NSString *clean = [pinCode stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    dispatch_sync(_statsQueue, ^{
        self->_pinCode = [clean copy];
        [self->_sessionTokens removeAllObjects];
        k93_rate_limiter_reset(&self->_authRateLimiter);
    });
}

- (BOOL)isLocalKOReaderSyncEnabled {
    __block BOOL en = YES;
    dispatch_sync(_statsQueue, ^{
        en = self->_localKOReaderSyncEnabled;
    });
    return en;
}

- (void)setLocalKOReaderSyncEnabled:(BOOL)localKOReaderSyncEnabled {
    dispatch_sync(_statsQueue, ^{
        self->_localKOReaderSyncEnabled = localKOReaderSyncEnabled;
    });
    if (self.running) {
        [self notifyStateChangeOnMain];
    }
}

- (void)loadSavedPreferences {
    K93ServerMode savedMode = [K93WiFiServer savedServerMode];
    BOOL savedPin = [K93WiFiServer savedPinEnabled];
    NSString *savedCode = [K93WiFiServer savedPinCode];
    BOOL savedKoSync = [K93WiFiServer savedLocalKOReaderSyncEnabled];
    dispatch_sync(_statsQueue, ^{
        self->_serverMode = savedMode;
        self->_pinEnabled = savedPin;
        self->_pinCode = [savedCode copy];
        self->_localKOReaderSyncEnabled = savedKoSync;
    });
}

- (void)savePreferences {
    [K93WiFiServer setSavedServerMode:self.serverMode];
    [K93WiFiServer setSavedPinEnabled:self.pinEnabled];
    [K93WiFiServer setSavedPinCode:self.pinCode];
    [K93WiFiServer setSavedLocalKOReaderSyncEnabled:self.localKOReaderSyncEnabled];
}

- (NSUInteger)uploadedFileCount {
    __block NSUInteger val = 0;
    dispatch_sync(_statsQueue, ^{
        val = self->_uploadedCount;
    });
    return val;
}

- (uint64_t)totalUploadedBytes {
    __block uint64_t val = 0;
    dispatch_sync(_statsQueue, ^{
        val = self->_uploadedBytes;
    });
    return val;
}

- (NSArray<NSString *> *)recentUploadedFilenames {
    __block NSArray<NSString *> *copy = nil;
    dispatch_sync(_statsQueue, ^{
        copy = [self->_recentUploads copy];
    });
    return copy ?: @[];
}

- (void)resetUploadStats {
    dispatch_sync(_statsQueue, ^{
        self->_uploadedCount = 0;
        self->_uploadedBytes = 0;
        [self->_recentUploads removeAllObjects];
    });
}

- (void)notifyStateChangeOnMain {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        id<K93WiFiServerDelegate> del = strongSelf.delegate;
        if ([del respondsToSelector:@selector(wifiServerDidChangeState:)]) {
            [del wifiServerDidChangeState:strongSelf];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerStateDidChangeNotification
                                                            object:strongSelf
                                                          userInfo:@{K93WiFiServerModeKey: @(strongSelf.serverMode)}];
    });
}

- (BOOL)startWithMode:(K93ServerMode)mode
                 port:(uint16_t)port
         loopbackOnly:(BOOL)loopbackOnly
                error:(NSError **)error {
    if (mode == K93ServerModeOff) {
        self.serverMode = K93ServerModeOff;
        [self stop];
        return YES;
    }

    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter]) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:-10
                                     userInfo:@{NSLocalizedDescriptionKey: @"Web Server module is disabled in Modules & Extensions."}];
        }
        return NO;
    }

    dispatch_sync(_statsQueue, ^{
        self->_serverMode = mode;
    });

    if (self.running) {
        [self notifyStateChangeOnMain];
        return YES;
    }
    return [self startOnPort:port loopbackOnly:loopbackOnly error:error];
}

- (BOOL)startOnPort:(uint16_t)port error:(NSError **)error {
    return [self startOnPort:port loopbackOnly:NO error:error];
}

- (BOOL)startOnPort:(uint16_t)port
       loopbackOnly:(BOOL)loopbackOnly
              error:(NSError **)error {
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter]) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:-10
                                     userInfo:@{NSLocalizedDescriptionKey: @"Web Server module is disabled in Modules & Extensions."}];
        }
        return NO;
    }

    if (self.serverMode == K93ServerModeOff) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:-11
                                     userInfo:@{NSLocalizedDescriptionKey: @"Server mode is set to Off."}];
        }
        return NO;
    }

    if (self.running) {
        return YES;
    }

    NSError *dirErr = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:self.rootDirectory
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirErr]) {
        if (error) *error = dirErr;
        return NO;
    }

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:errno
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to create server socket"}];
        }
        return NO;
    }

    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = loopbackOnly ? htonl(INADDR_LOOPBACK) : htonl(INADDR_ANY);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        int saved = errno;
        close(fd);
        if (error) {
            NSString *msg = [NSString stringWithFormat:@"bind() failed on port %u: %s",
                             (unsigned)port, strerror(saved)];
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:saved
                                     userInfo:@{NSLocalizedDescriptionKey: msg}];
        }
        return NO;
    }

    if (listen(fd, 16) < 0) {
        int saved = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:saved
                                     userInfo:@{NSLocalizedDescriptionKey: @"listen() failed"}];
        }
        return NO;
    }

    struct sockaddr_in actual;
    socklen_t actualLen = sizeof(actual);
    if (getsockname(fd, (struct sockaddr *)&actual, &actualLen) == 0) {
        self.boundPort = ntohs(actual.sin_port);
    } else {
        self.boundPort = port;
    }

    [self resetUploadStats];

    _listenFD = fd;
    self.loopbackOnly = loopbackOnly;
    self.running = YES;

    __weak typeof(self) weakSelf = self;
    dispatch_async(_acceptQueue, ^{
        [weakSelf acceptLoopWithFD:fd];
    });

    [self notifyStateChangeOnMain];
    return YES;
}

- (void)stop {
    BOOL wasRunning = self.running;
    self.running = NO;
    int fd = _listenFD;
    _listenFD = -1;
    if (fd >= 0) {
        shutdown(fd, SHUT_RDWR);
        close(fd);
    }
    self.boundPort = 0;
    dispatch_sync(_statsQueue, ^{
        self->_acceptPausedForBackground = NO;
        [self->_sessionTokens removeAllObjects];
        k93_rate_limiter_reset(&self->_authRateLimiter);
    });
    [self endBackgroundTaskSafely];
    if (wasRunning) {
        [self notifyStateChangeOnMain];
    }
}

#pragma mark - Socket Accept & Request Dispatch

- (void)acceptLoopWithFD:(int)listenFD {
    while (self.running) {
        struct sockaddr_in clientAddr;
        socklen_t clientLen = sizeof(clientAddr);
        int clientFD = accept(listenFD, (struct sockaddr *)&clientAddr, &clientLen);
        if (clientFD < 0) {
            if (errno == EINTR && self.running) continue;
            break;
        }

        __block BOOL acceptPaused = NO;
        dispatch_sync(_statsQueue, ^{
            acceptPaused = self->_acceptPausedForBackground;
        });
        if (acceptPaused) {
            static const char kDrainBody[] = "{\"ok\":false,\"error\":\"Server draining for background\"}";
            k93_send_response(clientFD, 503, "Service Unavailable",
                              "application/json; charset=utf-8",
                              kDrainBody, sizeof(kDrainBody) - 1);
            close(clientFD);
            continue;
        }

        int one = 1;
#ifdef SO_NOSIGPIPE
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
        struct timeval tv;
        tv.tv_sec = 30;
        tv.tv_usec = 0;
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        __weak typeof(self) weakSelf = self;
        dispatch_async(_clientQueue, ^{
            @autoreleasepool {
                [weakSelf handleClientFD:clientFD];
            }
        });
    }
}

- (NSString *)issueSessionToken {
    uint8_t raw[16];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(raw), raw) != errSecSuccess) {
        arc4random_buf(raw, sizeof(raw));
    }
    char hex[33];
    k93_sec_format_token_hex(raw, hex);
    NSString *token = [NSString stringWithUTF8String:hex];
    dispatch_sync(_statsQueue, ^{
        [self->_sessionTokens addObject:token];
        while (self->_sessionTokens.count > K93_MAX_SESSION_TOKENS) {
            [self->_sessionTokens removeObjectAtIndex:0];
        }
        k93_rate_limiter_reset(&self->_authRateLimiter);
    });
    return token;
}

- (BOOL)isValidSessionToken:(NSString *)token {
    if (token.length != 32) return NO;
    __block BOOL matched = NO;
    dispatch_sync(_statsQueue, ^{
        for (NSString *candidate in self->_sessionTokens) {
            if (k93_const_time_equal(token, candidate)) {
                matched = YES;
                break;
            }
        }
    });
    return matched;
}

- (void)revokeSessionToken:(nullable NSString *)token {
    if (token.length == 0) return;
    dispatch_sync(_statsQueue, ^{
        NSIndexSet *matches = [self->_sessionTokens indexesOfObjectsPassingTest:^BOOL(NSString *cand, NSUInteger idx, BOOL *stop) {
            (void)idx; (void)stop;
            return k93_const_time_equal(token, cand);
        }];
        if (matches.count > 0) {
            [self->_sessionTokens removeObjectsAtIndexes:matches];
        }
    });
}

typedef NS_ENUM(NSInteger, K93AuthCheckStatus) {
    K93AuthCheckAuthorized = 0,
    K93AuthCheckUnauthorized = 1,
    K93AuthCheckRateLimited = 2
};

- (K93AuthCheckStatus)checkAuthorizationWithHeaders:(NSDictionary<NSString *, NSString *> *)headers
                                        queryParams:(NSDictionary<NSString *, NSString *> *)queryParams
                                         retryAfter:(nullable int *)outRetryAfter {
    (void)queryParams;
    if (outRetryAfter) *outRetryAfter = 0;
    K93ServerMode mode = self.serverMode;
    if (mode != K93ServerModeFullControl) {
        return K93AuthCheckAuthorized;
    }
    if (!self.pinEnabled) {
        return K93AuthCheckAuthorized;
    }
    NSString *expected = self.pinCode;
    if (expected.length == 0) {
        return K93AuthCheckAuthorized;
    }

    NSString *sessionToken = k93_extract_cookie(headers[@"cookie"], @"k93_session");
    if (sessionToken.length > 0 && [self isValidSessionToken:sessionToken]) {
        return K93AuthCheckAuthorized;
    }

    NSString *hdrPin = headers[@"x-k93-pin"];
    NSString *authHdr = headers[@"authorization"];
    BOOL hasBasic = (authHdr.length > 6 && [[authHdr substringToIndex:6].lowercaseString isEqualToString:@"basic "]);
    if (hdrPin.length == 0 && !hasBasic) {
        return K93AuthCheckUnauthorized;
    }

    __block BOOL allowed = YES;
    __block int retryAfter = 0;
    double nowSec = CACurrentMediaTime();
    dispatch_sync(_statsQueue, ^{
        allowed = k93_rate_limiter_allow(&self->_authRateLimiter, nowSec, &retryAfter);
    });
    if (!allowed) {
        if (outRetryAfter) *outRetryAfter = retryAfter;
        return K93AuthCheckRateLimited;
    }

    BOOL matched = NO;
    if (hdrPin.length > 0 && k93_const_time_equal(hdrPin, expected)) {
        matched = YES;
    } else if (hasBasic) {
        NSString *b64 = [[authHdr substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSData *dec = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
        if (dec.length > 0) {
            NSString *pair = [[NSString alloc] initWithData:dec encoding:NSUTF8StringEncoding];
            NSRange colon = pair ? [pair rangeOfString:@":"] : NSMakeRange(NSNotFound, 0);
            if (colon.location != NSNotFound) {
                NSString *pass = [pair substringFromIndex:colon.location + 1];
                if (pass.length > 0 && k93_const_time_equal(pass, expected)) {
                    matched = YES;
                }
            }
        }
    }

    if (matched) {
        dispatch_sync(_statsQueue, ^{
            k93_rate_limiter_reset(&self->_authRateLimiter);
        });
        return K93AuthCheckAuthorized;
    }

    double failSec = CACurrentMediaTime();
    dispatch_sync(_statsQueue, ^{
        k93_rate_limiter_record_failure(&self->_authRateLimiter, failSec);
    });
    return K93AuthCheckUnauthorized;
}

- (BOOL)isRequestAuthorizedWithHeaders:(NSDictionary<NSString *, NSString *> *)headers
                           queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    return ([self checkAuthorizationWithHeaders:headers queryParams:queryParams retryAfter:NULL] == K93AuthCheckAuthorized);
}

- (nullable NSData *)readSmallBodyFromFD:(int)fd
                                 headers:(NSDictionary<NSString *, NSString *> *)headers
                             initialBody:(const uint8_t *)initialBody
                          initialBodyLen:(size_t)initialBodyLen
                                maxBytes:(size_t)maxBytes
                              statusCode:(int *)outErrorCode {
    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        if (initialBodyLen > 0) {
            if (initialBodyLen > maxBytes) {
                if (outErrorCode) *outErrorCode = 413;
                return nil;
            }
            return [NSData dataWithBytes:initialBody length:initialBodyLen];
        }
        return [NSData data];
    }
    uint64_t cl = 0;
    if (!k93_parse_content_length(clStr, &cl)) {
        if (outErrorCode) *outErrorCode = 400;
        return nil;
    }
    if (cl > (uint64_t)maxBytes) {
        if (outErrorCode) *outErrorCode = 413;
        return nil;
    }
    if (cl == 0) {
        return [NSData data];
    }

    NSMutableData *buf = [NSMutableData dataWithCapacity:(NSUInteger)cl];
    if (initialBodyLen > 0) {
        size_t take = MIN(initialBodyLen, (size_t)cl);
        [buf appendBytes:initialBody length:take];
    }

    uint8_t chunk[4096];
    while ((uint64_t)buf.length < cl) {
        size_t want = MIN(sizeof(chunk), (size_t)(cl - (uint64_t)buf.length));
        ssize_t n = recv(fd, chunk, want, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (outErrorCode) *outErrorCode = 400;
            return nil;
        }
        if (n == 0) {
            if (outErrorCode) *outErrorCode = 400;
            return nil;
        }
        [buf appendBytes:chunk length:(size_t)n];
    }
    return buf;
}

- (nullable NSDictionary *)readJSONDictionaryFromFD:(int)fd
                                            headers:(NSDictionary<NSString *, NSString *> *)headers
                                        initialBody:(const uint8_t *)initialBody
                                     initialBodyLen:(size_t)initialBodyLen {
    int errCode = 0;
    NSData *body = [self readSmallBodyFromFD:fd
                                     headers:headers
                                 initialBody:initialBody
                              initialBodyLen:initialBodyLen
                                    maxBytes:K93_HTTP_MAX_JSON_BODY
                                  statusCode:&errCode];
    if (!body) {
        if (errCode == 413) {
            k93_send_error(fd, 413, "Payload Too Large", @"Request body too large");
        } else {
            k93_send_error(fd, 400, "Bad Request", @"Failed to read request body");
        }
        return nil;
    }
    if (body.length == 0) {
        return @{};
    }
    NSError *jsonErr = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:body options:0 error:&jsonErr];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid JSON object");
        return nil;
    }
    return (NSDictionary *)obj;
}

- (void)handleClientFD:(int)fd {
    dispatch_sync(_statsQueue, ^{
        self->_activeConnections++;
    });
    [self processClientFD:fd];
    __block BOOL triggerDrainFinish = NO;
    dispatch_sync(_statsQueue, ^{
        if (self->_activeConnections > 0) {
            self->_activeConnections--;
        }
        if (self->_activeConnections == 0 &&
            self->_isBackgrounded &&
            self->_bgTaskId != UIBackgroundTaskInvalid) {
            triggerDrainFinish = YES;
        }
    });
    if (triggerDrainFinish) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finishBackgroundDrainIfNeeded];
        });
    }
}

- (void)processClientFD:(int)fd {
    uint8_t headerBuf[K93_HTTP_MAX_HEADER_SIZE + 1];
    size_t received = 0;
    size_t headerEnd = 0;
    BOOL foundHeaders = NO;

    while (received < K93_HTTP_MAX_HEADER_SIZE) {
        ssize_t n = recv(fd, headerBuf + received, K93_HTTP_MAX_HEADER_SIZE - received, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return;
        }
        if (n == 0) {
            close(fd);
            return;
        }
        received += (size_t)n;
        headerBuf[received] = '\0';

        for (size_t i = 0; i + 3 < received; i++) {
            if (headerBuf[i] == '\r' && headerBuf[i + 1] == '\n' &&
                headerBuf[i + 2] == '\r' && headerBuf[i + 3] == '\n') {
                headerEnd = i + 4;
                foundHeaders = YES;
                break;
            }
        }
        if (foundHeaders) break;
    }

    if (!foundHeaders) {
        k93_send_error(fd, 431, "Request Header Fields Too Large", @"headers too large");
        close(fd);
        return;
    }

    NSString *headerStr = [[NSString alloc] initWithBytes:headerBuf
                                                   length:headerEnd
                                                 encoding:NSUTF8StringEncoding];
    if (!headerStr) {
        headerStr = [[NSString alloc] initWithBytes:headerBuf
                                             length:headerEnd
                                           encoding:NSISOLatin1StringEncoding];
    }
    NSArray<NSString *> *lines = [headerStr componentsSeparatedByString:@"\r\n"];
    if (lines.count == 0) {
        k93_send_error(fd, 400, "Bad Request", @"empty request");
        close(fd);
        return;
    }

    NSArray<NSString *> *reqParts = [lines[0] componentsSeparatedByString:@" "];
    if (reqParts.count < 2) {
        k93_send_error(fd, 400, "Bad Request", @"malformed request line");
        close(fd);
        return;
    }

    double reqStartTime = CACurrentMediaTime();
    NSString *method = reqParts[0].uppercaseString;
    NSString *rawPath = reqParts[1];
    NSRange qRange = [rawPath rangeOfString:@"?"];
    NSString *path = (qRange.location != NSNotFound) ? [rawPath substringToIndex:qRange.location] : rawPath;
    NSString *queryStr = (qRange.location != NSNotFound) ? [rawPath substringFromIndex:qRange.location + 1] : @"";
    NSDictionary<NSString *, NSString *> *queryParams = k93_parse_query_string(queryStr);

    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location != NSNotFound) {
            NSString *k = [[line substringToIndex:colon.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
            NSString *v = [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (k.length > 0) {
                if (([k isEqualToString:@"host"] || [k isEqualToString:@"content-length"]) &&
                    headers[k] != nil && ![headers[k] isEqualToString:v]) {
                    k93_send_error(fd, 400, "Bad Request", @"Conflicting duplicate header");
                    close(fd);
                    return;
                }
                headers[k] = v;
            }
        }
    }

    const uint8_t *initialBody = headerBuf + headerEnd;
    size_t initialBodyLen = received - headerEnd;
    K93ServerMode mode = self.serverMode;

    /* 0a. Strict Host Header Allowlist (blocks DNS rebinding) */
    NSString *en0IP = [K93WiFiServer deviceWiFiIPAddress];
    NSString *hostHeader = headers[@"host"];
    uint16_t activePort = self.boundPort;
    if (!k93_sec_validate_host(hostHeader.UTF8String, en0IP.UTF8String, activePort)) {
        static const char kInvalidHostBody[] = "{\"error\":\"Invalid Host header\"}";
        k93_send_response(fd, 403, "Forbidden", "application/json; charset=utf-8",
                          kInvalidHostBody, sizeof(kInvalidHostBody) - 1);
        close(fd);
        return;
    }

    /* 0b. CSRF / Origin Guard on ALL mutating routes (POST/PUT/DELETE/PATCH).
     * Native KOReader kosync clients (POST /users/create, PUT /syncs/progress) do not send
     * X-K93-CSRF or Origin headers; if a browser Origin header IS present, CSRF is strictly enforced. */
    BOOL isKoSyncProtocolRoute = ([path isEqualToString:@"/users/create"] ||
                                  [path isEqualToString:@"/users/auth"] ||
                                  [path isEqualToString:@"/syncs/progress"] ||
                                  [path hasPrefix:@"/syncs/progress/"]);
    BOOL isLocalOPDSRoute = ([path isEqualToString:@"/opds"] ||
                             [path isEqualToString:@"/opds/all"] ||
                             [path isEqualToString:@"/opds/search"] ||
                             [path isEqualToString:@"/opds/opensearch.xml"]);
    BOOL skipCsrfForNativeKoSync = (isKoSyncProtocolRoute && headers[@"origin"].length == 0);
    if (!skipCsrfForNativeKoSync) {
        k93_csrf_result_t csrfRes = k93_sec_check_csrf(method.UTF8String,
                                                       headers[@"x-k93-csrf"].UTF8String,
                                                       headers[@"origin"].UTF8String,
                                                       hostHeader.UTF8String,
                                                       en0IP.UTF8String,
                                                       activePort);
        if (csrfRes != K93_CSRF_OK) {
            NSString *msg = (csrfRes == K93_CSRF_ERR_ORIGIN_MISMATCH)
                ? @"Origin header mismatch"
                : @"Missing or invalid X-K93-CSRF header";
            k93_send_error(fd, 403, "Forbidden", msg);
            close(fd);
            return;
        }
    }

    /* 1. Public shell / JS / health / auth status routes */
    if ([method isEqualToString:@"GET"] && ([path isEqualToString:@"/"] || [path isEqualToString:@"/index.html"])) {
        size_t htmlLen = 0;
        const char *html = (mode == K93ServerModeSimpleUpload)
            ? k93_center_simple_html(&htmlLen)
            : k93_center_full_html(&htmlLen);
        k93_send_response(fd, 200, "OK", "text/html; charset=utf-8", html, htmlLen);
        close(fd);
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/k93center.js"] &&
        mode != K93ServerModeSimpleUpload) {
        size_t jsLen = 0;
        const char *js = k93_center_js(&jsLen);
        k93_send_response(fd, 200, "OK", "application/javascript; charset=utf-8", js, jsLen);
        close(fd);
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/k93reader.js"] &&
        mode != K93ServerModeSimpleUpload) {
        size_t jsLen = 0;
        const char *js = k93_center_reader_js(&jsLen);
        k93_send_response(fd, 200, "OK", "application/javascript; charset=utf-8", js, jsLen);
        close(fd);
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/health"]) {
        BOOL pinReq = (mode == K93ServerModeFullControl && self.pinEnabled && self.pinCode.length > 0);
        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"app": @"K93Reader",
            @"version": k93_app_version(),
            @"mode": [K93WiFiServer modeIdentifier:mode],
            @"pinRequired": @(pinReq),
            @"localKOReaderSyncEnabled": @(self.localKOReaderSyncEnabled),
            @"uploads": @([self uploadedFileCount])
        });
        close(fd);
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/auth/status"]) {
        BOOL pinReq = (mode == K93ServerModeFullControl && self.pinEnabled && self.pinCode.length > 0);
        BOOL authed = [self isRequestAuthorizedWithHeaders:headers queryParams:queryParams];
        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"mode": [K93WiFiServer modeIdentifier:mode],
            @"pinRequired": @(pinReq),
            @"authenticated": @(authed)
        });
        close(fd);
        return;
    }

    /* 2. Mode enforcement: Read-Only blocks ALL non-GET/HEAD mutations */
    if (mode == K93ServerModeReadOnly && ![method isEqualToString:@"GET"] && ![method isEqualToString:@"HEAD"]) {
        k93_send_error(fd, 403, "Forbidden", @"Server is in Read-Only mode");
        close(fd);
        return;
    }

    /* 3. Mode enforcement: Simple Upload ONLY permits GET /books, GET /api/books, POST /upload, POST /api/upload */
    if (mode == K93ServerModeSimpleUpload) {
        BOOL isList = ([method isEqualToString:@"GET"] && ([path isEqualToString:@"/books"] || [path isEqualToString:@"/api/books"]));
        BOOL isUpload = ([method isEqualToString:@"POST"] && ([path isEqualToString:@"/upload"] || [path isEqualToString:@"/api/upload"]));
        if (!isList && !isUpload) {
            k93_send_error(fd, 403, "Forbidden", @"Endpoint disabled in Simple Upload mode");
            close(fd);
            return;
        }
    }

    /* 3b. Local KOReader kosync REST protocol (self-authenticated via x-auth-user / x-auth-key) */
    if (isKoSyncProtocolRoute) {
        if (!self.localKOReaderSyncEnabled) {
            k93_send_error(fd, 403, "Forbidden", @"Local KOReader Sync is disabled");
            close(fd);
            return;
        }
        [self handleLocalKoSyncFD:fd
                           method:method
                             path:path
                          headers:headers
                      initialBody:initialBody
                   initialBodyLen:initialBodyLen];
        close(fd);
        return;
    }

    /* 3c. Local KOReader OPDS 1.2 catalog (enforces PIN via Basic Auth or cookie when PIN active) */
    if (isLocalOPDSRoute) {
        if (!self.localKOReaderSyncEnabled) {
            k93_send_error(fd, 403, "Forbidden", @"Local KOReader OPDS is disabled");
            close(fd);
            return;
        }
        int retryAfter = 0;
        K93AuthCheckStatus authSt = [self checkAuthorizationWithHeaders:headers queryParams:queryParams retryAfter:&retryAfter];
        if (authSt == K93AuthCheckRateLimited) {
            char extra[64];
            snprintf(extra, sizeof(extra), "Retry-After: %d\r\n", retryAfter);
            k93_send_json_extra(fd, 429, "Too Many Requests", extra, @{
                @"ok": @NO,
                @"error": @"Too many failed PIN attempts. Wait 60 seconds.",
                @"retryAfter": @(retryAfter)
            });
            close(fd);
            return;
        }
        if (authSt != K93AuthCheckAuthorized) {
            const char *msg = "{\"ok\":false,\"error\":\"PIN required\"}";
            k93_send_response_extra(fd, 401, "Unauthorized",
                                    "application/json; charset=utf-8",
                                    "WWW-Authenticate: Basic realm=\"K93Reader OPDS\"\r\n",
                                    msg, strlen(msg));
            close(fd);
            return;
        }
        if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/opds"]) {
            [self handleLocalOPDSRootFD:fd hostHeader:hostHeader];
        } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/opds/all"]) {
            [self handleLocalOPDSBooksFD:fd hostHeader:hostHeader searchQuery:nil];
        } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/opds/search"]) {
            [self handleLocalOPDSBooksFD:fd hostHeader:hostHeader searchQuery:(queryParams[@"q"] ?: queryParams[@"searchTerms"])];
        } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/opds/opensearch.xml"]) {
            [self handleLocalOPDSOpenSearchFD:fd hostHeader:hostHeader];
        } else {
            k93_send_error(fd, 405, "Method Not Allowed", @"Method not allowed");
        }
        close(fd);
        return;
    }

    /* 4. Auth endpoints (Full Control PIN login / logout) */
    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/auth"]) {
        [self handleAuthLoginFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
        close(fd);
        return;
    }
    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/auth/logout"]) {
        NSString *tok = k93_extract_cookie(headers[@"cookie"], @"k93_session");
        [self revokeSessionToken:tok];
        k93_send_json_extra(fd, 200, "OK",
                            "Set-Cookie: k93_session=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict\r\n",
                            @{@"ok": @YES, @"authenticated": @NO});
        close(fd);
        return;
    }

    /* 5. PIN enforcement for Full Control mode */
    {
        int retryAfter = 0;
        K93AuthCheckStatus authSt = [self checkAuthorizationWithHeaders:headers queryParams:queryParams retryAfter:&retryAfter];
        if (authSt == K93AuthCheckRateLimited) {
            char extra[64];
            snprintf(extra, sizeof(extra), "Retry-After: %d\r\n", retryAfter);
            k93_send_json_extra(fd, 429, "Too Many Requests", extra, @{
                @"ok": @NO,
                @"error": @"Too many failed PIN attempts. Wait 60 seconds.",
                @"retryAfter": @(retryAfter)
            });
            close(fd);
            return;
        }
        if (authSt != K93AuthCheckAuthorized) {
            k93_send_error(fd, 401, "Unauthorized", @"PIN required");
            close(fd);
            return;
        }
    }

    /* 6. Route dispatch */
    BOOL isGetOrHead = ([method isEqualToString:@"GET"] || [method isEqualToString:@"HEAD"]);
    NSInteger loggedStatus = 200;
    if ([path isEqualToString:@"/api/telemetry/sessions"] ||
        [path isEqualToString:@"/api/telemetry/latest"] ||
        [path hasPrefix:@"/api/telemetry/export/"]) {
        loggedStatus = [self handleTelemetryFD:fd method:method path:path query:queryStr];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/status"]) {
        [self handleGetStatusFD:fd];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/koreader-local"]) {
        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"enabled": @(self.localKOReaderSyncEnabled),
            @"opdsURL": [self opdsURLString],
            @"kosyncURL": [self kosyncURLString]
        });
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/koreader-local"]) {
        [self handleUpdateLocalKOReaderSyncFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/certs"]) {
        [self handleGetCertsFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/certs/upload"]) {
        [self handleUploadCertsFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/certs/refresh-mozilla"]) {
        [self handleRefreshMozillaCertsFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/certs/reset"]) {
        [self handleResetCertsFD:fd];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/backup"]) {
        [self handleBackupFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/restore"]) {
        [self handleRestoreFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && ([path isEqualToString:@"/books"] || [path isEqualToString:@"/api/books"])) {
        [self handleGetBooksFD:fd];
    } else if ([method isEqualToString:@"GET"] && [path hasPrefix:@"/books/"] && path.length > 7) {
        [self handleDownloadBookFD:fd encodedName:[path substringFromIndex:7]];
    } else if ([method isEqualToString:@"GET"] && k93_extract_book_mid_suffix(path, @"/download") != nil) {
        [self handleDownloadBookFD:fd encodedName:k93_extract_book_mid_suffix(path, @"/download")];
    } else if (isGetOrHead && k93_extract_book_mid_suffix(path, @"/file") != nil) {
        [self handleServeBookFileFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/file") headers:headers isHead:[method isEqualToString:@"HEAD"]];
    } else if ([method isEqualToString:@"GET"] && k93_extract_book_mid_suffix(path, @"/cover") != nil) {
        [self handleGetBookCoverFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/cover")];
    } else if ([method isEqualToString:@"GET"] && k93_extract_book_mid_suffix(path, @"/reader-meta") != nil) {
        [self handleGetReaderMetaFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/reader-meta")];
    } else if ([method isEqualToString:@"GET"] && k93_split_book_mid_segment(path, @"/chapter/", NULL, NULL)) {
        NSString *mid = nil, *chIdx = nil;
        k93_split_book_mid_segment(path, @"/chapter/", &mid, &chIdx);
        [self handleGetReaderChapterFD:fd bookIdentifier:mid chapterIndexStr:chIdx];
    } else if ([method isEqualToString:@"GET"] && k93_split_book_mid_segment(path, @"/cbz-page/", NULL, NULL)) {
        NSString *mid = nil, *pgIdx = nil;
        k93_split_book_mid_segment(path, @"/cbz-page/", &mid, &pgIdx);
        [self handleGetCBZPageFD:fd bookIdentifier:mid pageIndexStr:pgIdx];
    } else if ([method isEqualToString:@"GET"] && k93_split_book_mid_segment(path, @"/djvu-page/", NULL, NULL)) {
        NSString *mid = nil, *pgIdx = nil;
        k93_split_book_mid_segment(path, @"/djvu-page/", &mid, &pgIdx);
        [self handleGetDjVuPageFD:fd bookIdentifier:mid pageIndexStr:pgIdx];
    } else if ([method isEqualToString:@"PUT"] && k93_extract_book_mid_suffix(path, @"/progress") != nil) {
        [self handleUpdateBookProgressFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/progress") headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && k93_extract_book_mid_suffix(path, @"/bookmarks") != nil) {
        [self handleGetBookBookmarksFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/bookmarks")];
    } else if ([method isEqualToString:@"POST"] && k93_extract_book_mid_suffix(path, @"/bookmarks") != nil) {
        [self handleAddBookBookmarkFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/bookmarks") headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && k93_split_book_mid_segment(path, @"/bookmarks/", NULL, NULL)) {
        NSString *mid = nil, *bmId = nil;
        k93_split_book_mid_segment(path, @"/bookmarks/", &mid, &bmId);
        [self handleDeleteBookBookmarkFD:fd bookIdentifier:mid bookmarkIdStr:bmId];
    } else if ([method isEqualToString:@"GET"] && k93_extract_book_mid_suffix(path, @"/annotations") != nil) {
        [self handleGetBookAnnotationsFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/annotations")];
    } else if ([method isEqualToString:@"POST"] && k93_extract_book_mid_suffix(path, @"/annotations") != nil) {
        [self handleAddBookAnnotationFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/annotations") headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && k93_split_book_mid_segment(path, @"/annotations/", NULL, NULL)) {
        NSString *mid = nil, *annId = nil;
        k93_split_book_mid_segment(path, @"/annotations/", &mid, &annId);
        [self handleDeleteBookAnnotationFD:fd bookIdentifier:mid annotationIdStr:annId queryParams:queryParams];
    } else if ([method isEqualToString:@"GET"] && k93_extract_book_mid_suffix(path, @"/drawings") != nil) {
        [self handleGetBookDrawingsFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/drawings") queryParams:queryParams];
    } else if ([method isEqualToString:@"POST"] && k93_extract_book_mid_suffix(path, @"/drawings") != nil) {
        [self handleAddBookDrawingFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/drawings") headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && k93_extract_book_mid_suffix(path, @"/drawings") != nil) {
        [self handleClearBookDrawingsFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/drawings") queryParams:queryParams];
    } else if ([method isEqualToString:@"DELETE"] && k93_split_book_mid_segment(path, @"/drawings/", NULL, NULL)) {
        NSString *mid = nil, *strokeId = nil;
        k93_split_book_mid_segment(path, @"/drawings/", &mid, &strokeId);
        [self handleDeleteBookDrawingFD:fd bookIdentifier:mid strokeIdStr:strokeId];
    } else if ([method isEqualToString:@"POST"] && ([path isEqualToString:@"/upload"] || [path isEqualToString:@"/api/upload"])) {
        [self handleUploadFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/collections"]) {
        [self handleGetCollectionsFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/books/batch"]) {
        [self handleBatchUpdateBooksFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && k93_extract_book_mid_suffix(path, @"/reset-progress") != nil) {
        [self handleResetProgressFD:fd encodedName:k93_extract_book_mid_suffix(path, @"/reset-progress") headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"PUT"] && k93_extract_book_mid_suffix(path, @"/cover") != nil) {
        [self handleUpdateBookCoverFD:fd bookIdentifier:k93_extract_book_mid_suffix(path, @"/cover") headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if (([method isEqualToString:@"PUT"] && [path hasPrefix:@"/api/books/"] && path.length > 11) ||
               ([method isEqualToString:@"POST"] && k93_extract_book_mid_suffix(path, @"/metadata") != nil)) {
        NSString *mid = k93_extract_book_mid_suffix(path, @"/metadata") ?: [path substringFromIndex:11];
        [self handleEditBookMetadataFD:fd encodedName:mid headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/books/"] && path.length > 7) {
        [self handleDeleteBookFD:fd encodedName:[path substringFromIndex:7]];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/api/books/"] && path.length > 11) {
        [self handleDeleteBookFD:fd encodedName:[path substringFromIndex:11]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/fonts"]) {
        [self handleGetFontsFD:fd];
    } else if (isGetOrHead && [path hasPrefix:@"/api/fonts/"] && path.length > 11) {
        [self handleGetFontFileFD:fd encodedName:[path substringFromIndex:11] isHead:[method isEqualToString:@"HEAD"]];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/fonts/import"]) {
        [self handleImportCuratedFontFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/fonts"]) {
        [self handleUploadFontFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && ([path isEqualToString:@"/api/fonts"] || [path hasPrefix:@"/api/fonts/"])) {
        NSString *ident = (path.length > 11) ? [path substringFromIndex:11] : nil;
        [self handleDeleteFontFD:fd identifier:ident queryParams:queryParams];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/dicts"]) {
        [self handleGetDictsFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/dicts/wikdict"]) {
        [self handleDownloadWikDictFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/dicts"]) {
        [self handleUploadDictsFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && ([path isEqualToString:@"/api/dicts"] || [path hasPrefix:@"/api/dicts/"])) {
        NSString *ident = (path.length > 11) ? [path substringFromIndex:11] : nil;
        [self handleDeleteDictFD:fd basename:ident queryParams:queryParams];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/stats"]) {
        [self handleGetStatsFD:fd queryParams:queryParams];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/stats/reset"]) {
        [self handleResetStatsFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/api/stats/day/"]) {
        [self handleDeleteStatsDayFD:fd isoDate:[path substringFromIndex:15]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/bookmarks"]) {
        [self handleGetBookmarksFD:fd query:queryParams[@"q"]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/bookmarks/export"]) {
        [self handleExportBookmarksFD:fd format:queryParams[@"format"]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/export/highlights"]) {
        [self handleExportHighlightsFD:fd format:queryParams[@"format"]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/opds"]) {
        [self handleGetOPDSFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/opds"]) {
        [self handleAddOPDSFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"PUT"] && [path hasPrefix:@"/api/opds/"]) {
        [self handleEditOPDSFD:fd indexStr:[path substringFromIndex:10] headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/api/opds/"]) {
        [self handleDeleteOPDSFD:fd indexStr:[path substringFromIndex:10]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/kosync"]) {
        [self handleGetKoSyncFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/kosync"]) {
        [self handleUpdateKoSyncFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/modules"]) {
        [self handleGetModulesFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/modules"]) {
        [self handleUpdateModuleFD:fd moduleId:nil headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"PUT"] && [path hasPrefix:@"/api/modules/"]) {
        [self handleUpdateModuleFD:fd moduleId:[path substringFromIndex:13] headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/settings"]) {
        [self handleGetSettingsFD:fd];
    } else if (([method isEqualToString:@"POST"] || [method isEqualToString:@"PUT"]) && [path isEqualToString:@"/api/settings"]) {
        [self handleUpdateSettingsFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/cache/clear"]) {
        [self handleClearCachesFD:fd];
    } else {
        loggedStatus = 404;
        k93_send_error(fd, 404, "Not Found", @"not found");
    }

    double reqMs = (CACurrentMediaTime() - reqStartTime) * 1000.0;
    [K93ReaderTelemetry recordWebServerRequestMethod:method
                                                path:path
                                          statusCode:loggedStatus
                                          durationMs:reqMs];
    close(fd);
}

#pragma mark - Auth Endpoint

- (void)handleAuthLoginFD:(int)fd
                  headers:(NSDictionary<NSString *, NSString *> *)headers
              initialBody:(const uint8_t *)initialBody
           initialBodyLen:(size_t)initialBodyLen {
    NSString *expected = self.pinCode;
    if (!self.pinEnabled || expected.length == 0) {
        k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"authenticated": @YES});
        return;
    }

    __block BOOL allowed = YES;
    __block int retryAfter = 0;
    double nowSec = CACurrentMediaTime();
    dispatch_sync(_statsQueue, ^{
        allowed = k93_rate_limiter_allow(&self->_authRateLimiter, nowSec, &retryAfter);
    });
    if (!allowed) {
        char extra[64];
        snprintf(extra, sizeof(extra), "Retry-After: %d\r\n", retryAfter);
        k93_send_json_extra(fd, 429, "Too Many Requests", extra, @{
            @"ok": @NO,
            @"error": @"Too many failed PIN attempts. Wait 60 seconds.",
            @"retryAfter": @(retryAfter)
        });
        return;
    }

    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *supplied = [body[@"pin"] isKindOfClass:[NSString class]] ? body[@"pin"] : [body[@"pin"] description];
    if (!supplied || !k93_const_time_equal(supplied, expected)) {
        double failSec = CACurrentMediaTime();
        dispatch_sync(_statsQueue, ^{
            k93_rate_limiter_record_failure(&self->_authRateLimiter, failSec);
        });
        k93_send_error(fd, 401, "Unauthorized", @"Invalid PIN");
        return;
    }

    NSString *sessionToken = [self issueSessionToken];
    NSString *cookieHdr = [NSString stringWithFormat:@"Set-Cookie: k93_session=%@; Path=/; HttpOnly; SameSite=Strict\r\n",
                           sessionToken];
    k93_send_json_extra(fd, 200, "OK", cookieHdr.UTF8String, @{@"ok": @YES, @"authenticated": @YES});
}

#pragma mark - Overview & Telemetry

- (void)handleGetStatusFD:(int)fd {
    UIDevice *dev = [UIDevice currentDevice];
    NSString *iosVersion = dev.systemVersion ?: @"8.4.1";
    NSString *devModel = dev.model ?: @"iPad";
    NSString *devName = dev.name ?: @"iPad";

    int batteryPct = -1;
    NSString *batteryStateStr = @"unknown";
    float rawBat = dev.batteryLevel;
    if (rawBat >= 0.0f && rawBat <= 1.0f) {
        batteryPct = (int)lroundf(rawBat * 100.0f);
    }
    switch (dev.batteryState) {
        case UIDeviceBatteryStateUnplugged: batteryStateStr = @"unplugged"; break;
        case UIDeviceBatteryStateCharging:  batteryStateStr = @"charging"; break;
        case UIDeviceBatteryStateFull:      batteryStateStr = @"full"; break;
        default:                            batteryStateStr = @"unknown"; break;
    }

    uint64_t rootFree = 0, rootTotal = 0, varFree = 0, varTotal = 0;
    k93_query_fs_space("/", &rootFree, &rootTotal);
    k93_query_fs_space("/var", &varFree, &varTotal);
    if (varTotal == 0 && self.rootDirectory.length > 0) {
        k93_query_fs_space(self.rootDirectory.UTF8String, &varFree, &varTotal);
    }

    uint64_t curRSS = 0, peakRSS = 0;
    k93_query_rss(&curRSS, &peakRSS);

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *items = k93_enumerate_book_relpaths(self.rootDirectory);
    NSMutableDictionary<NSString *, NSNumber *> *countsByFmt = [NSMutableDictionary dictionary];
    NSUInteger totalBooks = 0;
    uint64_t totalBytes = 0;
    for (NSString *relPath in items) {
        NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:relPath];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
        if (!attrs || ![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;
        totalBooks++;
        totalBytes += [attrs[NSFileSize] unsignedLongLongValue];
        NSString *badge = K93BookFormatCategoryBadgeTitle(K93BookFormatFromPath(relPath));
        countsByFmt[badge] = @([countsByFmt[badge] unsignedIntegerValue] + 1);
    }

    K93CacheStats *cacheStats = [[K93LibraryManager sharedManager] cacheStats];
    NSInteger schemaVer = [self activeDatabase].schemaVersion;

    NSDictionary *payload = @{
        @"ok": @YES,
        @"app": @"K93Reader",
        @"version": k93_app_version(),
        @"iosVersion": iosVersion,
        @"deviceModel": devModel,
        @"deviceName": devName,
        @"batteryLevel": @(batteryPct),
        @"batteryState": batteryStateStr,
        @"storageRootFreeBytes": @(rootFree),
        @"storageRootTotalBytes": @(rootTotal),
        @"storageVarFreeBytes": @(varFree),
        @"storageVarTotalBytes": @(varTotal),
        @"rssMB": @((double)curRSS / (1024.0 * 1024.0)),
        @"peakRssMB": @((double)peakRSS / (1024.0 * 1024.0)),
        @"mode": [K93WiFiServer modeIdentifier:self.serverMode],
        @"pinEnabled": @(self.pinEnabled),
        @"localKOReaderSyncEnabled": @(self.localKOReaderSyncEnabled),
        @"uploadsSessionCount": @([self uploadedFileCount]),
        @"uploadsSessionBytes": @([self totalUploadedBytes]),
        @"library": @{
            @"totalBooks": @(totalBooks),
            @"totalBytes": @(totalBytes),
            @"countsByFormat": countsByFmt,
            @"coverCacheCount": @(cacheStats ? cacheStats.coverDiskFileCount : 0),
            @"coverCacheBytes": @(cacheStats ? cacheStats.coverDiskBytes : 0),
            @"chapterCacheCount": @(cacheStats ? cacheStats.chapterCacheEntryCount : 0),
            @"schemaVersion": @(schemaVer)
        }
    };
    k93_send_json_obj(fd, 200, "OK", payload);
}

#pragma mark - Backup & Restore (miniz ZIP)

- (NSDictionary *)currentPreferencesDictionary {
    return [self currentPreferencesDictionaryIncludeSecrets:NO];
}

- (NSDictionary *)currentPreferencesDictionaryIncludeSecrets:(BOOL)includeSecrets {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    K93BookSettings *def = [K93BookSettings defaultSettingsForBookId:0];

    NSString *fontFamily = [ud stringForKey:K93DefaultFontFamilyKey] ?: def.fontFamily;
    double fontSize = [ud objectForKey:K93DefaultFontSizeKey] ? [ud doubleForKey:K93DefaultFontSizeKey] : def.fontSize;
    double lineHeight = [ud objectForKey:K93DefaultLineHeightKey] ? [ud doubleForKey:K93DefaultLineHeightKey] : def.lineHeight;
    double marginH = [ud objectForKey:K93DefaultMarginHorizontalKey] ? [ud doubleForKey:K93DefaultMarginHorizontalKey] : def.marginHorizontal;
    double marginV = [ud objectForKey:K93DefaultMarginVerticalKey] ? [ud doubleForKey:K93DefaultMarginVerticalKey] : def.marginVertical;
    NSInteger align = [ud objectForKey:K93DefaultTextAlignmentKey] ? [ud integerForKey:K93DefaultTextAlignmentKey] : (NSInteger)def.textAlignment;
    NSString *tapZone = [ud stringForKey:K93DefaultTapZonePresetKey] ?: @"standard";
    BOOL showProg = [ud objectForKey:K93DefaultShowProgressBarKey] ? [ud boolForKey:K93DefaultShowProgressBarKey] : YES;

    NSMutableArray *opdsArr = [NSMutableArray array];
    for (K93OPDSCatalog *cat in [[K93OPDSClient sharedClient] savedCatalogs]) {
        [opdsArr addObject:[cat toDictionaryIncludePassword:includeSecrets]];
    }

    K93KoSyncClient *ks = [K93KoSyncClient sharedClient];
    return @{
        @"version": k93_app_version(),
        @"themeMode": @((NSInteger)[K93Theme savedGlobalThemeMode]),
        @"fontFamily": fontFamily,
        @"fontSize": @(fontSize),
        @"lineHeight": @(lineHeight),
        @"marginHorizontal": @(marginH),
        @"marginVertical": @(marginV),
        @"textAlignment": @(align),
        @"tapZonePreset": tapZone,
        @"showProgressBar": @(showProg),
        @"modules": [[K93ModuleRegistry sharedRegistry] serializedState] ?: @{},
        @"opdsCatalogs": opdsArr,
        @"kosync": @{
            @"serverURL": ks.serverURL ?: @"",
            @"username": ks.username ?: @""
        }
    };
}

- (void)applyPreferencesDictionary:(NSDictionary *)prefs preserveControlCenter:(BOOL)preserveCC {
    if (![prefs isKindOfClass:[NSDictionary class]]) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    if ([prefs[@"themeMode"] isKindOfClass:[NSNumber class]]) {
        NSInteger tm = [prefs[@"themeMode"] integerValue];
        if (tm >= K93ThemeModeDay && tm <= K93ThemeModeWarmNight) {
            [K93Theme setSavedGlobalThemeMode:(K93ThemeMode)tm];
        }
    }
    if ([prefs[@"fontFamily"] isKindOfClass:[NSString class]] && [prefs[@"fontFamily"] length] > 0) {
        [ud setObject:prefs[@"fontFamily"] forKey:K93DefaultFontFamilyKey];
    }
    if ([prefs[@"fontSize"] isKindOfClass:[NSNumber class]]) {
        double v = MIN(34.0, MAX(12.0, [prefs[@"fontSize"] doubleValue]));
        [ud setDouble:v forKey:K93DefaultFontSizeKey];
    }
    if ([prefs[@"lineHeight"] isKindOfClass:[NSNumber class]]) {
        double v = MIN(1.8, MAX(1.1, [prefs[@"lineHeight"] doubleValue]));
        [ud setDouble:v forKey:K93DefaultLineHeightKey];
    }
    if ([prefs[@"marginHorizontal"] isKindOfClass:[NSNumber class]]) {
        double v = MIN(96.0, MAX(16.0, [prefs[@"marginHorizontal"] doubleValue]));
        [ud setDouble:v forKey:K93DefaultMarginHorizontalKey];
    }
    if ([prefs[@"marginVertical"] isKindOfClass:[NSNumber class]]) {
        double v = MIN(80.0, MAX(16.0, [prefs[@"marginVertical"] doubleValue]));
        [ud setDouble:v forKey:K93DefaultMarginVerticalKey];
    }
    if ([prefs[@"textAlignment"] isKindOfClass:[NSNumber class]]) {
        NSInteger a = [prefs[@"textAlignment"] integerValue];
        [ud setInteger:(a == 0 ? 0 : 1) forKey:K93DefaultTextAlignmentKey];
    }
    if ([prefs[@"tapZonePreset"] isKindOfClass:[NSString class]]) {
        NSString *tz = prefs[@"tapZonePreset"];
        if ([tz isEqualToString:@"standard"] || [tz isEqualToString:@"left_next"] ||
            [tz isEqualToString:@"right_only"] || [tz isEqualToString:@"vertical"]) {
            [ud setObject:tz forKey:K93DefaultTapZonePresetKey];
        }
    }
    if ([prefs[@"showProgressBar"] isKindOfClass:[NSNumber class]]) {
        [ud setBool:[prefs[@"showProgressBar"] boolValue] forKey:K93DefaultShowProgressBarKey];
    }
    [ud synchronize];

    if ([prefs[@"modules"] isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *mods = [prefs[@"modules"] mutableCopy];
        if (preserveCC) {
            mods[K93ModuleIdControlCenter] = @YES;
        }
        [[K93ModuleRegistry sharedRegistry] applyModuleStatesFromDictionary:mods];
    }

    if ([prefs[@"opdsCatalogs"] isKindOfClass:[NSArray class]]) {
        NSArray *saved = prefs[@"opdsCatalogs"];
        K93OPDSClient *opds = [K93OPDSClient sharedClient];
        while ([opds savedCatalogs].count > 0) {
            [opds removeCatalogAtIndex:0];
        }
        for (id item in saved) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *c = (NSDictionary *)item;
            NSString *name = [c[@"name"] isKindOfClass:[NSString class]] ? c[@"name"] : @"";
            NSString *url = [c[@"url"] isKindOfClass:[NSString class]] ? c[@"url"] :
                            ([c[@"urlString"] isKindOfClass:[NSString class]] ? c[@"urlString"] : @"");
            NSString *user = [c[@"username"] isKindOfClass:[NSString class]] ? c[@"username"] : nil;
            NSString *pass = [c[@"password"] isKindOfClass:[NSString class]] ? c[@"password"] : nil;
            if (name.length > 0 && url.length > 0) {
                [opds addCatalogWithName:name urlString:url username:user password:pass];
            }
        }
    }

    if ([prefs[@"kosync"] isKindOfClass:[NSDictionary class]]) {
        NSDictionary *ksDict = prefs[@"kosync"];
        NSString *url = [ksDict[@"serverURL"] isKindOfClass:[NSString class]] ? ksDict[@"serverURL"] : @"";
        NSString *user = [ksDict[@"username"] isKindOfClass:[NSString class]] ? ksDict[@"username"] : @"";
        if (url.length > 0) {
            [[K93KoSyncClient sharedClient] configureServerURL:url username:user plainPassword:nil];
        }
    }
}

- (void)handleBackupFD:(int)fd {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_backup_%d_%u", getpid(), arc4random()]];
    [fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *snapPath = [tmpDir stringByAppendingPathComponent:@"library.sqlite"];
    NSString *zipPath = [tmpDir stringByAppendingPathComponent:@"K93Reader-Backup.zip"];

    K93Database *db = [self activeDatabase];
    NSError *bkErr = nil;
    BOOL hasDB = [db backupDatabaseToPath:snapPath error:&bkErr];
    if (!hasDB) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 500, "Internal Server Error",
                       bkErr.localizedDescription ?: @"Atomic SQLite hot backup failed");
        return;
    }

    NSDictionary *prefs = [self currentPreferencesDictionaryIncludeSecrets:YES];
    NSData *prefsData = [NSJSONSerialization dataWithJSONObject:prefs options:NSJSONWritingPrettyPrinted error:nil] ?: [NSData data];

    NSDictionary *manifest = @{
        @"app": @"K93Reader",
        @"version": k93_app_version(),
        @"schemaVersion": @(db.schemaVersion),
        @"createdAt": @((long long)[[NSDate date] timeIntervalSince1970]),
        @"includesDatabase": @(hasDB)
    };
    NSData *manData = [NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:nil] ?: [NSData data];

    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_writer_init_file(&zip, zipPath.UTF8String, 0)) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to initialize backup ZIP");
        return;
    }

    BOOL zipOK = YES;
    if (hasDB) {
        zipOK = zipOK && mz_zip_writer_add_file(&zip, "library.sqlite", snapPath.UTF8String, NULL, 0, MZ_DEFAULT_COMPRESSION);
    }
    zipOK = zipOK && mz_zip_writer_add_mem(&zip, "preferences.json", prefsData.bytes, prefsData.length, MZ_DEFAULT_COMPRESSION);
    zipOK = zipOK && mz_zip_writer_add_mem(&zip, "manifest.json", manData.bytes, manData.length, MZ_DEFAULT_COMPRESSION);
    {
        NSArray<K93PageDrawing *> *allDrw = [db allDrawings] ?: @[];
        size_t dcnt = allDrw.count;
        k93_export_drawing_t *cDrw = dcnt > 0 ? (k93_export_drawing_t *)calloc(dcnt, sizeof(k93_export_drawing_t)) : NULL;
        if (dcnt > 0 && !cDrw) {
            zipOK = NO;
        } else {
            for (size_t i = 0; i < dcnt; i++) {
                K93PageDrawing *d = allDrw[i];
                cDrw[i].id = d.drawingId;
                cDrw[i].book_id = d.bookId;
                cDrw[i].page_index = (int32_t)d.pageIndex;
                cDrw[i].tool = (int32_t)d.tool;
                cDrw[i].color_argb = d.colorARGB;
                cDrw[i].width_norm = (double)d.widthNorm;
                cDrw[i].bbox_min_x = (double)d.bboxMinX;
                cDrw[i].bbox_min_y = (double)d.bboxMinY;
                cDrw[i].bbox_max_x = (double)d.bboxMaxX;
                cDrw[i].bbox_max_y = (double)d.bboxMaxY;
                cDrw[i].points_blob = (const uint8_t *)d.pointsBlob.bytes;
                cDrw[i].points_blob_len = d.pointsBlob.length;
                cDrw[i].created_at = d.createdAt;
                cDrw[i].updated_at = d.updatedAt;
            }
            size_t drwJsonLen = 0;
            char *drwJson = k93_export_format_drawings_json(cDrw, dcnt, [[NSDate date] timeIntervalSince1970], &drwJsonLen);
            free(cDrw);
            if (drwJson) {
                zipOK = zipOK && mz_zip_writer_add_mem(&zip, "page_drawings.json", drwJson, drwJsonLen, MZ_DEFAULT_COMPRESSION);
                free(drwJson);
            }
        }
    }
    zipOK = zipOK && mz_zip_writer_finalize_archive(&zip);
    mz_zip_writer_end(&zip);
    [fm removeItemAtPath:snapPath error:nil];

    if (!zipOK) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to write backup ZIP");
        return;
    }

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *dlName = [NSString stringWithFormat:@"K93Reader-Backup-%@.zip", [df stringFromDate:[NSDate date]]];
    k93_stream_file_fd(fd, zipPath, "application/zip", dlName);
    [fm removeItemAtPath:tmpDir error:nil];
}

- (void)handleRestoreFD:(int)fd
                headers:(NSDictionary<NSString *, NSString *> *)headers
            initialBody:(const uint8_t *)initialBody
         initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    long long contentLength = [clStr longLongValue];
    if (contentLength <= 0 || contentLength > K93_HTTP_MAX_RESTORE_BYTES) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid backup size");
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_restore_%d_%u", getpid(), arc4random()]];
    [fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *zipPath = nil;
    NSString *ct = headers[@"content-type"] ?: @"";
    char boundary[K93_MULTIPART_MAX_BOUNDARY];
    if (k93r_multipart_extract_boundary(ct.UTF8String, boundary, sizeof(boundary)) == K93_MP_OK) {
        k93_multipart_parser_t *parser = k93_multipart_create(boundary, tmpDir.UTF8String, NULL);
        if (!parser) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Restore parser init failed");
            return;
        }
        k93_mp_status_t status = K93_MP_OK;
        long long remaining = contentLength;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            status = k93r_multipart_feed(parser, initialBody, take);
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && remaining > 0 && status == K93_MP_OK) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; status = K93_MP_ERR_IO; break; }
            if (n == 0) break;
            remaining -= n;
            status = k93r_multipart_feed(parser, ioBuf, (size_t)n);
        }
        free(ioBuf);
        if (status == K93_MP_OK) status = k93r_multipart_finish(parser);
        if (status == K93_MP_DONE && k93_multipart_files_completed(parser) > 0) {
            const char *saved = k93_multipart_last_saved_path(parser);
            if (saved && saved[0]) zipPath = [NSString stringWithUTF8String:saved];
        }
        k93_multipart_destroy(parser);
    } else {
        zipPath = [tmpDir stringByAppendingPathComponent:@"restore.zip"];
        int outFD = open(zipPath.UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (outFD < 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Could not write temp backup file");
            return;
        }
        long long remaining = contentLength;
        BOOL writeOK = YES;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            if (write(outFD, initialBody, take) != (ssize_t)take) writeOK = NO;
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && writeOK && remaining > 0) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; writeOK = NO; break; }
            if (n == 0) break;
            if (write(outFD, ioBuf, (size_t)n) != n) { writeOK = NO; break; }
            remaining -= n;
        }
        free(ioBuf);
        close(outFD);
        if (!writeOK || remaining != 0) zipPath = nil;
    }

    if (!zipPath || ![fm fileExistsAtPath:zipPath]) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 400, "Bad Request", @"Backup file upload incomplete");
        return;
    }

    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_reader_init_file(&zip, zipPath.UTF8String, 0)) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 400, "Bad Request", @"Invalid ZIP backup archive");
        return;
    }

    int dbIdx = mz_zip_reader_locate_file(&zip, "library.sqlite", NULL, 0);
    int prefIdx = mz_zip_reader_locate_file(&zip, "preferences.json", NULL, 0);
    if (dbIdx < 0 && prefIdx < 0) {
        mz_zip_reader_end(&zip);
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 400, "Bad Request", @"Backup archive missing library.sqlite and preferences.json");
        return;
    }

    BOOL restoredDB = NO;
    BOOL restoredPrefs = NO;

    if (dbIdx >= 0) {
        NSString *extractedDB = [tmpDir stringByAppendingPathComponent:@"extracted.sqlite"];
        if (!mz_zip_reader_extract_to_file(&zip, (mz_uint)dbIdx, extractedDB.UTF8String, 0)) {
            mz_zip_reader_end(&zip);
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request", @"Failed to extract library.sqlite from backup");
            return;
        }

        NSError *rstErr = nil;
        BOOL restored = [[self activeDatabase] restoreDatabaseFromPath:extractedDB error:&rstErr];
        if (!restored) {
            mz_zip_reader_end(&zip);
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request",
                           rstErr.localizedDescription ?: @"Corrupt or invalid library.sqlite in backup");
            return;
        }
        restoredDB = YES;
    }

    if (prefIdx >= 0) {
        size_t prefSz = 0;
        void *prefMem = mz_zip_reader_extract_to_heap(&zip, (mz_uint)prefIdx, &prefSz, 0);
        if (prefMem && prefSz > 0 && prefSz <= 2 * 1024 * 1024) {
            NSData *pd = [NSData dataWithBytes:prefMem length:prefSz];
            id obj = [NSJSONSerialization JSONObjectWithData:pd options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                [self applyPreferencesDictionary:(NSDictionary *)obj preserveControlCenter:YES];
                restoredPrefs = YES;
            }
        }
        if (prefMem) mz_free(prefMem);
    }

    mz_zip_reader_end(&zip);
    [fm removeItemAtPath:tmpDir error:nil];

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"restoredDatabase": @(restoredDB),
        @"restoredPreferences": @(restoredPrefs)
    });

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.onBooksChanged) strongSelf.onBooksChanged(nil);
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

#pragma mark - Library Endpoints

- (void)handleGetBooksFD:(int)fd {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *sorted = k93_enumerate_book_relpaths(self.rootDirectory);

    NSMutableDictionary<NSString *, K93Book *> *dbByPath = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, K93Book *> *dbByName = [NSMutableDictionary dictionary];
    NSArray<K93Book *> *dbBooks = [[self activeDatabase] allBooksSortedBy:K93SortOrderTitle searchQuery:nil];
    for (K93Book *b in dbBooks) {
        if (b.filePath.length > 0) dbByPath[b.filePath] = b;
        NSString *fn = b.fileName.length > 0 ? b.fileName : b.filePath.lastPathComponent;
        if (fn.length > 0 && !dbByName[fn]) dbByName[fn] = b;
    }

    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
    for (NSString *relPath in sorted) {
        NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:relPath];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
        if (!attrs || ![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;

        unsigned long long sz = [attrs[NSFileSize] unsignedLongLongValue];
        NSDate *modDate = attrs[NSFileModificationDate];
        long long mtime = modDate ? (long long)[modDate timeIntervalSince1970] : 0;
        NSString *leafName = relPath.lastPathComponent;
        NSString *dirRel = [relPath stringByDeletingLastPathComponent];
        if ([dirRel isEqualToString:@"."]) dirRel = @"";
        K93BookFormat fmt = K93BookFormatFromPath(leafName);
        NSString *fmtBadge = K93BookFormatBadgeTitle(fmt);
        K93Book *meta = dbByPath[fullPath] ?: dbByName[leafName];

        [result addObject:@{
            @"id": @(meta ? meta.bookId : 0),
            @"name": relPath,
            @"fileName": leafName,
            @"folderRelPath": (meta && meta.folderRelPath.length > 0) ? meta.folderRelPath : (dirRel ?: @""),
            @"seriesName": (meta && meta.seriesName.length > 0) ? meta.seriesName : @"",
            @"readingStatus": @(meta ? meta.readingStatus : K93ReadingStatusUnread),
            @"title": (meta && meta.title.length > 0) ? meta.title : [leafName stringByDeletingPathExtension],
            @"author": (meta && meta.author.length > 0) ? meta.author : @"",
            @"format": fmtBadge,
            @"size": @(sz),
            @"mtime": @(mtime),
            @"progress": @(meta ? meta.progress : 0.0),
            @"currentPage": @(meta ? meta.currentPage : 0),
            @"totalPages": @(meta ? meta.totalPages : 0),
            @"durationSec": @(meta ? meta.durationSeconds : 0.0),
            @"lastPositionSec": @(meta ? meta.lastPositionSeconds : 0.0),
            @"lastOpened": @(meta ? meta.lastOpened : 0.0)
        }];
    }
    k93_send_json_obj(fd, 200, "OK", result);
}

- (void)handleDownloadBookFD:(int)fd encodedName:(NSString *)encodedName {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"invalid or unsafe filename");
        return;
    }
    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    if (![self isFilePathStrictlyInsideLibraryRoot:fullPath]) {
        k93_send_error(fd, 403, "Forbidden", @"invalid or unsafe filename");
        return;
    }
    if (!k93_stream_file_fd(fd, fullPath, "application/octet-stream", safeName.lastPathComponent)) {
        k93_send_error(fd, 404, "Not Found", @"book not found");
    }
}

- (void)handleEditBookMetadataFD:(int)fd
                     encodedName:(NSString *)encodedName
                         headers:(NSDictionary<NSString *, NSString *> *)headers
                     initialBody:(const uint8_t *)initialBody
                  initialBodyLen:(size_t)initialBodyLen {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"invalid or unsafe filename");
        return;
    }
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    if (![self isFilePathStrictlyInsideLibraryRoot:fullPath] ||
        ![[NSFileManager defaultManager] fileExistsAtPath:fullPath]) {
        k93_send_error(fd, 404, "Not Found", @"book not found");
        return;
    }

    K93Database *db = [self activeDatabase];
    K93Book *book = [db bookForPath:fullPath];
    if (!book) {
        book = [[K93LibraryManager sharedManager] refreshBookAtPath:fullPath];
    }
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"book not indexed in database");
        return;
    }

    NSString *newTitle = [body[@"title"] isKindOfClass:[NSString class]]
        ? [body[@"title"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : book.title;
    NSString *newAuthor = [body[@"author"] isKindOfClass:[NSString class]]
        ? [body[@"author"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : book.author;
    if (newTitle.length == 0) newTitle = [safeName stringByDeletingPathExtension];

    BOOL ok = [db updateTitle:newTitle author:newAuthor ?: @"" forBookId:book.bookId];
    if (!ok) {
        k93_send_error(fd, 500, "Internal Server Error", @"failed to update metadata");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"name": safeName,
        @"title": newTitle,
        @"author": newAuthor ?: @""
    });

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

- (void)handleResetProgressFD:(int)fd
                  encodedName:(NSString *)encodedName
                      headers:(NSDictionary<NSString *, NSString *> *)headers
                  initialBody:(const uint8_t *)initialBody
               initialBodyLen:(size_t)initialBodyLen {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"invalid or unsafe filename");
        return;
    }
    BOOL alsoResetStats = NO;
    uint64_t resetCL = 0;
    if (headers[@"content-length"] && k93_parse_content_length(headers[@"content-length"], &resetCL) && resetCL > 0) {
        NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
        if (!body) return;
        id rawRS = body[@"alsoResetStats"] ?: body[@"resetStats"];
        if ([rawRS isKindOfClass:[NSNumber class]]) {
            alsoResetStats = [(NSNumber *)rawRS boolValue];
        }
    }
    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    if (![self isFilePathStrictlyInsideLibraryRoot:fullPath]) {
        k93_send_error(fd, 403, "Forbidden", @"invalid or unsafe filename");
        return;
    }
    K93Database *db = [self activeDatabase];
    K93Book *book = [db bookForPath:fullPath];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"book not found in database");
        return;
    }
    if (![db resetProgressForBookId:book.bookId alsoResetStats:alsoResetStats]) {
        k93_send_error(fd, 500, "Internal Server Error", @"failed to reset progress");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"name": safeName, @"alsoResetStats": @(alsoResetStats)});
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

- (void)handleUploadFD:(int)fd
               headers:(NSDictionary<NSString *, NSString *> *)headers
           initialBody:(const uint8_t *)initialBody
        initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *rawRelPath = headers[@"x-k93-relative-path"];
    NSString *derivedSeries = @"";
    NSString *relDir = @"";
    if (rawRelPath.length > 0) {
        NSString *sanitizedRel = [K93WiFiServer sanitizeRelativeUploadPath:rawRelPath
                                                             derivedSeries:&derivedSeries];
        if (!sanitizedRel) {
            k93_send_error(fd, 400, "Bad Request", @"Invalid X-K93-Relative-Path header (path traversal rejected)");
            return;
        }
        relDir = sanitizedRel;
    }

    NSString *contentType = headers[@"content-type"];
    if (!contentType) {
        k93_send_error(fd, 400, "Bad Request", @"missing Content-Type");
        return;
    }

    char boundary[K93_MULTIPART_MAX_BOUNDARY];
    if (k93r_multipart_extract_boundary(contentType.UTF8String, boundary, sizeof(boundary)) != K93_MP_OK) {
        k93_send_error(fd, 400, "Bad Request", @"missing multipart boundary");
        return;
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    uint64_t parsedCL = 0;
    if (!k93_parse_content_length(clStr, &parsedCL) || parsedCL == 0 ||
        parsedCL > (2ULL * 1024ULL * 1024ULL * 1024ULL)) {
        k93_send_error(fd, parsedCL > (2ULL * 1024ULL * 1024ULL * 1024ULL) ? 413 : 400,
                       parsedCL > (2ULL * 1024ULL * 1024ULL * 1024ULL) ? "Payload Too Large" : "Bad Request",
                       @"invalid Content-Length");
        return;
    }
    long long contentLength = (long long)parsedCL;

    NSString *destDir = self.rootDirectory;
    if (relDir.length > 0) {
        NSString *stdRoot = [self.rootDirectory stringByStandardizingPath];
        NSString *candidateDir = [[self.rootDirectory stringByAppendingPathComponent:relDir] stringByStandardizingPath];
        NSString *rootPrefix = [stdRoot hasSuffix:@"/"] ? stdRoot : [stdRoot stringByAppendingString:@"/"];
        if (![candidateDir hasPrefix:rootPrefix]) {
            k93_send_error(fd, 400, "Bad Request", @"Invalid relative destination directory");
            return;
        }
        NSError *mkdirErr = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:candidateDir
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&mkdirErr]) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to create relative upload directory");
            return;
        }
        destDir = candidateDir;
    }

    NSMutableArray<NSDictionary *> *completedFiles = [NSMutableArray array];
    k93_upload_ctx_t uploadCtx = { .files = completedFiles };
    k93_mp_callbacks_t cbs;
    memset(&cbs, 0, sizeof(cbs));
    cbs.on_file_end = k93_on_upload_file_end;
    cbs.user_data = &uploadCtx;

    k93_multipart_parser_t *parser = k93_multipart_create(boundary, destDir.UTF8String, &cbs);
    if (!parser) {
        k93_send_error(fd, 500, "Internal Server Error", @"parser init failed");
        return;
    }

    k93_mp_status_t status = K93_MP_OK;
    long long remaining = contentLength;

    if (initialBodyLen > 0) {
        size_t take = initialBodyLen;
        if ((long long)take > remaining) take = (size_t)remaining;
        status = k93r_multipart_feed(parser, initialBody, take);
        remaining -= (long long)take;
    }

    uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
    if (!ioBuf) {
        k93_multipart_destroy(parser);
        k93_send_error(fd, 500, "Internal Server Error", @"out of memory");
        return;
    }

    while (remaining > 0 && status == K93_MP_OK) {
        size_t want = K93_HTTP_IO_CHUNK_SIZE;
        if ((long long)want > remaining) want = (size_t)remaining;
        ssize_t n = recv(fd, ioBuf, want, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            status = K93_MP_ERR_IO;
            break;
        }
        if (n == 0) break;
        remaining -= n;
        status = k93r_multipart_feed(parser, ioBuf, (size_t)n);
    }

    free(ioBuf);

    if (status == K93_MP_OK) {
        status = k93r_multipart_finish(parser);
    }

    if (status != K93_MP_DONE || k93_multipart_files_completed(parser) == 0) {
        k93_multipart_destroy(parser);
        k93_send_error(fd, 400, "Bad Request", @"multipart upload failed");
        return;
    }

    NSString *lastName = [NSString stringWithUTF8String:k93_multipart_last_filename(parser)] ?: @"";
    NSString *lastPath = [NSString stringWithUTF8String:k93_multipart_last_saved_path(parser)] ?: @"";
    uint64_t lastBytes = k93_multipart_last_file_bytes(parser);
    k93_multipart_destroy(parser);

    if (completedFiles.count == 0) {
        [completedFiles addObject:@{@"filename": lastName, @"path": lastPath, @"bytes": @(lastBytes)}];
    }

    /* Populate folder_relpath and derived series_name in SQLite for uploaded books. */
    K93Database *db = [self activeDatabase];
    BOOL isSharedLibraryRoot = [[self.rootDirectory stringByStandardizingPath]
                                isEqualToString:[[K93LibraryManager sharedManager].rootDirectory stringByStandardizingPath]];
    for (NSDictionary *entry in completedFiles) {
        NSString *fp = entry[@"path"];
        if (fp.length == 0 || !k93_is_supported_book_filename(fp.lastPathComponent)) continue;
        K93Book *bk = nil;
        if (isSharedLibraryRoot) {
            bk = [[K93LibraryManager sharedManager] refreshBookAtPath:fp];
        } else {
            bk = [db bookForPath:fp];
        }
        if (bk && bk.bookId > 0) {
            if (relDir.length > 0) {
                [db updateFolderRelPath:relDir forBookId:bk.bookId];
            }
            if (derivedSeries.length > 0 && bk.seriesName.length == 0) {
                [db updateSeriesName:derivedSeries seriesIndex:bk.seriesIndex forBookId:bk.bookId];
            }
        }
    }

    __block NSUInteger newCount = 0;
    dispatch_sync(_statsQueue, ^{
        for (NSDictionary *entry in completedFiles) {
            NSString *fn = entry[@"filename"];
            uint64_t b = [entry[@"bytes"] unsignedLongLongValue];
            self->_uploadedCount += 1;
            self->_uploadedBytes += b;
            if (fn.length > 0) {
                [self->_recentUploads insertObject:fn atIndex:0];
                if (self->_recentUploads.count > K93_MAX_RECENT_UPLOADS) {
                    [self->_recentUploads removeLastObject];
                }
            }
        }
        newCount = self->_uploadedCount;
    });

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"filename": lastName,
        @"bytes": @(lastBytes),
        @"filesCount": @(completedFiles.count),
        @"folderRelPath": relDir ?: @"",
        @"seriesName": derivedSeries ?: @""
    });

    NSArray<NSDictionary *> *uploadedSnapshot = [completedFiles copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        for (NSDictionary *entry in uploadedSnapshot) {
            NSString *fn = entry[@"filename"];
            NSString *fp = entry[@"path"];
            uint64_t b = [entry[@"bytes"] unsignedLongLongValue];
            K93WiFiServerChangeBlock cb = strongSelf.onBooksChanged;
            if (cb) cb(fp);
            id<K93WiFiServerDelegate> del = strongSelf.delegate;
            if ([del respondsToSelector:@selector(wifiServer:didUploadFile:path:bytes:)]) {
                [del wifiServer:strongSelf didUploadFile:fn path:fp bytes:b];
            }
            [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerDidUploadFileNotification
                                                                object:strongSelf
                                                              userInfo:@{
                                                                  K93WiFiServerFilenameKey: fn,
                                                                  K93WiFiServerFilePathKey: fp,
                                                                  K93WiFiServerBytesKey: @(b),
                                                                  K93WiFiServerUploadCountKey: @(newCount)
                                                              }];
        }
    });
}

#pragma mark - Client-Side Cover Replacement (PUT /api/books/{id}/cover)

- (void)handleUpdateBookCoverFD:(int)fd
                 bookIdentifier:(NSString *)bookIdentifier
                        headers:(NSDictionary<NSString *, NSString *> *)headers
                    initialBody:(const uint8_t *)initialBody
                 initialBodyLen:(size_t)initialBodyLen {
    if (bookIdentifier.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"Missing book identifier");
        return;
    }

    K93Database *db = [self activeDatabase];
    K93Book *book = nil;
    if (k93_is_ascii_digits(bookIdentifier, 18)) {
        int64_t bid = [bookIdentifier longLongValue];
        if (bid > 0) {
            book = [db bookForId:bid];
        }
    }
    if (!book) {
        NSString *safeRel = k93_validate_book_url_name(bookIdentifier);
        if (safeRel) {
            NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeRel];
            book = [db bookForPath:fullPath];
        }
    }
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }

    int errCode = 0;
    NSData *jpegData = [self readSmallBodyFromFD:fd
                                         headers:headers
                                     initialBody:initialBody
                                  initialBodyLen:initialBodyLen
                                        maxBytes:(size_t)K93_HTTP_MAX_COVER_BYTES
                                      statusCode:&errCode];
    if (!jpegData) {
        if (errCode == 413) {
            k93_send_error(fd, 413, "Payload Too Large", @"Cover JPEG exceeds 2 MB limit");
        } else {
            k93_send_error(fd, 400, "Bad Request", @"Failed to read cover image body");
        }
        return;
    }

    /* Validate JPEG SOI header (0xFF 0xD8 0xFF) without decoding pixels on iPad. */
    if (jpegData.length < 16) {
        k93_send_error(fd, 400, "Bad Request", @"Cover payload too small");
        return;
    }
    const uint8_t *bytes = (const uint8_t *)jpegData.bytes;
    if (!(bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF)) {
        k93_send_error(fd, 400, "Bad Request", @"Cover payload must be a downscaled JPEG image");
        return;
    }

    NSString *coversDir = [self.rootDirectory stringByAppendingPathComponent:@".covers"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:coversDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create .covers directory");
        return;
    }

    NSString *stem = (book.partialMD5.length == 32)
        ? book.partialMD5
        : [NSString stringWithFormat:@"book_%lld", book.bookId];
    NSString *coverPath = [coversDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jpg", stem]];

    NSError *writeErr = nil;
    if (![jpegData writeToFile:coverPath options:NSDataWritingAtomic error:&writeErr]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to write cover JPEG");
        return;
    }

    [db updateCoverCachePath:coverPath forBookId:book.bookId];
    [[K93LibraryManager sharedManager] clearMemoryCache];

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"bookId": @(book.bookId),
        @"coverPath": coverPath,
        @"bytes": @(jpegData.length)
    });

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

- (K93Database *)activeDatabase {
    return self.database ?: [K93Database sharedDatabase];
}

- (K93StarDictManager *)activeStarDictManager {
    return self.starDictManager ?: [K93StarDictManager sharedManager];
}

#pragma mark - Collections & Batch Book Updates (/api/collections, /api/books/batch)

- (void)handleGetCollectionsFD:(int)fd {
    K93Database *db = [self activeDatabase];
    NSArray<NSString *> *names = [db allCollectionNames] ?: @[];
    NSArray<K93Collection *> *cols = [db allCollections] ?: @[];
    NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:cols.count];
    for (K93Collection *c in cols) {
        [items addObject:@{
            @"id": @(c.collectionId),
            @"name": c.name ?: @"",
            @"bookCount": @(c.bookCount)
        }];
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"collections": names,
        @"items": items
    });
}

- (void)handleBatchUpdateBooksFD:(int)fd
                         headers:(NSDictionary<NSString *, NSString *> *)headers
                     initialBody:(const uint8_t *)initialBody
                  initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    id rawIds = body[@"ids"];
    if (![rawIds isKindOfClass:[NSArray class]] || [(NSArray *)rawIds count] == 0) {
        k93_send_error(fd, 400, "Bad Request", @"ids must be a non-empty array of book IDs");
        return;
    }
    NSArray *rawIdArray = (NSArray *)rawIds;
    if (rawIdArray.count > 5000) {
        k93_send_error(fd, 400, "Bad Request", @"Too many book IDs in batch request");
        return;
    }

    NSMutableArray<NSNumber *> *bookIds = [NSMutableArray arrayWithCapacity:rawIdArray.count];
    for (id item in rawIdArray) {
        int64_t bid = 0;
        if ([item isKindOfClass:[NSNumber class]]) {
            bid = [(NSNumber *)item longLongValue];
        } else if ([item isKindOfClass:[NSString class]]) {
            bid = [(NSString *)item longLongValue];
        }
        if (bid <= 0) {
            k93_send_error(fd, 400, "Bad Request", @"All book IDs must be positive integers");
            return;
        }
        [bookIds addObject:@(bid)];
    }

    NSString *seriesName = nil;
    id rawSeries = body[@"series_name"];
    if (rawSeries != nil && rawSeries != [NSNull null]) {
        if (![rawSeries isKindOfClass:[NSString class]]) {
            k93_send_error(fd, 400, "Bad Request", @"series_name must be a string");
            return;
        }
        seriesName = [(NSString *)rawSeries stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }

    NSNumber *readingStatus = nil;
    id rawStatus = body[@"reading_status"];
    if (rawStatus != nil && rawStatus != [NSNull null]) {
        if ([rawStatus isKindOfClass:[NSNumber class]]) {
            NSInteger st = [(NSNumber *)rawStatus integerValue];
            if (st < K93ReadingStatusUnread || st > K93ReadingStatusFinished) {
                k93_send_error(fd, 400, "Bad Request", @"reading_status must be 0, 1, or 2");
                return;
            }
            readingStatus = @(st);
        } else if ([rawStatus isKindOfClass:[NSString class]]) {
            NSString *s = [[(NSString *)rawStatus stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
            if ([s isEqualToString:@"0"] || [s isEqualToString:@"unread"]) {
                readingStatus = @(K93ReadingStatusUnread);
            } else if ([s isEqualToString:@"1"] || [s isEqualToString:@"reading"]) {
                readingStatus = @(K93ReadingStatusReading);
            } else if ([s isEqualToString:@"2"] || [s isEqualToString:@"finished"]) {
                readingStatus = @(K93ReadingStatusFinished);
            } else {
                k93_send_error(fd, 400, "Bad Request", @"Invalid reading_status value");
                return;
            }
        } else {
            k93_send_error(fd, 400, "Bad Request", @"reading_status must be integer or status name");
            return;
        }
    }

    NSString *collectionName = nil;
    id rawCol = body[@"collection"];
    if (rawCol != nil && rawCol != [NSNull null]) {
        if (![rawCol isKindOfClass:[NSString class]]) {
            k93_send_error(fd, 400, "Bad Request", @"collection must be a string");
            return;
        }
        NSString *trimmedCol = [(NSString *)rawCol stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmedCol.length > 0) {
            collectionName = trimmedCol;
        }
    }

    if (seriesName == nil && readingStatus == nil && collectionName == nil) {
        k93_send_error(fd, 400, "Bad Request", @"Provide series_name, reading_status, or collection");
        return;
    }

    BOOL isSettingUnread = (readingStatus != nil && readingStatus.integerValue == K93ReadingStatusUnread);
    BOOL resetProgress = isSettingUnread;
    id rawResetProg = body[@"resetProgress"] ?: body[@"reset_progress"];
    if ([rawResetProg isKindOfClass:[NSNumber class]]) {
        resetProgress = [(NSNumber *)rawResetProg boolValue];
    }
    BOOL alsoResetStats = NO;
    id rawResetStats = body[@"alsoResetStats"] ?: body[@"resetStats"] ?: body[@"also_reset_stats"];
    if ([rawResetStats isKindOfClass:[NSNumber class]]) {
        alsoResetStats = [(NSNumber *)rawResetStats boolValue];
    }

    NSInteger updated = [[self activeDatabase] batchUpdateBookIds:bookIds
                                                       seriesName:seriesName
                                                    readingStatus:readingStatus
                                                   collectionName:collectionName
                                          resetProgressWhenUnread:resetProgress
                                                   alsoResetStats:alsoResetStats];
    if (updated < 0) {
        k93_send_error(fd, 500, "Internal Server Error", @"Batch update transaction failed");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"updatedCount": @(updated),
        @"resetProgress": @(isSettingUnread && resetProgress),
        @"alsoResetStats": @(isSettingUnread && resetProgress && alsoResetStats)
    });

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

#pragma mark - Offline StarDict Dictionary Endpoints (/api/dicts)

- (void)handleGetDictsFD:(int)fd {
    K93StarDictManager *mgr = [self activeStarDictManager];
    NSArray<NSDictionary<NSString *, id> *> *dicts = [mgr dictionariesJSONArray] ?: @[];
    NSArray<NSDictionary<NSString *, id> *> *wikdict = [mgr wikDictCatalogWithStatus] ?: @[];
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"dictsDir": mgr.dictionariesDirectory ?: @"",
        @"totalResidentBytes": @([mgr totalResidentBytes]),
        @"dictionaries": dicts,
        @"wikdictCatalog": wikdict
    });
}

- (void)handleDownloadWikDictFD:(int)fd
                        headers:(NSDictionary<NSString *, NSString *> *)headers
                    initialBody:(const uint8_t *)initialBody
                 initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *rawPair = [body[@"pair"] isKindOfClass:[NSString class]] ? body[@"pair"] : @"";
    NSString *pair = [[rawPair stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (pair.length == 0 || ![K93StarDictManager wikDictURLStringForPair:pair]) {
        k93_send_error(fd, 400, "Bad Request", @"Unsupported WikDict language pair");
        return;
    }

    struct timeval tv;
    tv.tv_sec = 180;
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    K93StarDictManager *mgr = [self activeStarDictManager];
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL dlOK = NO;
    __block NSString *dlBase = nil;
    __block NSError *dlErr = nil;

    [mgr downloadWikDictPair:pair completion:^(BOOL success, NSString * _Nullable installedBasename, NSError * _Nullable error) {
        dlOK = success;
        dlBase = [installedBasename copy];
        dlErr = error;
        dispatch_semaphore_signal(sem);
    }];

    long waitRes = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(180.0 * NSEC_PER_SEC)));
    if (waitRes != 0) {
        k93_send_error(fd, 504, "Gateway Timeout", @"WikDict download timed out");
        return;
    }
    if (!dlOK) {
        k93_send_error(fd, 502, "Bad Gateway", dlErr.localizedDescription ?: @"WikDict download failed");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"pair": pair,
        @"basename": dlBase ?: @"",
        @"totalResidentBytes": @([mgr totalResidentBytes]),
        @"dictionaries": [mgr dictionariesJSONArray] ?: @[],
        @"wikdictCatalog": [mgr wikDictCatalogWithStatus] ?: @[]
    });
}

- (void)handleUploadDictsFD:(int)fd
                    headers:(NSDictionary<NSString *, NSString *> *)headers
                initialBody:(const uint8_t *)initialBody
             initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    uint64_t parsedCL = 0;
    if (!k93_parse_content_length(clStr, &parsedCL) || parsedCL == 0 || parsedCL > (uint64_t)K93_HTTP_MAX_DICT_BYTES) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid dictionary upload size (max 256 MB)");
        return;
    }
    long long contentLength = (long long)parsedCL;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_dict_%d_%u", getpid(), arc4random()]];
    if (![fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create dictionary staging directory");
        return;
    }

    NSMutableArray<NSDictionary *> *stagedFiles = [NSMutableArray array];
    NSString *ct = headers[@"content-type"] ?: @"";
    char boundary[K93_MULTIPART_MAX_BOUNDARY];

    if (k93r_multipart_extract_boundary(ct.UTF8String, boundary, sizeof(boundary)) == K93_MP_OK) {
        k93_upload_ctx_t uploadCtx = { .files = stagedFiles };
        k93_mp_callbacks_t cbs;
        memset(&cbs, 0, sizeof(cbs));
        cbs.on_file_begin = k93_on_dict_file_begin;
        cbs.on_file_end = k93_on_upload_file_end;
        cbs.user_data = &uploadCtx;

        k93_multipart_parser_t *parser = k93_multipart_create(boundary, tmpDir.UTF8String, &cbs);
        if (!parser) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Dictionary multipart parser init failed");
            return;
        }
        k93_mp_status_t status = K93_MP_OK;
        long long remaining = contentLength;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            status = k93r_multipart_feed(parser, initialBody, take);
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && remaining > 0 && status == K93_MP_OK) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; status = K93_MP_ERR_IO; break; }
            if (n == 0) break;
            remaining -= n;
            status = k93r_multipart_feed(parser, ioBuf, (size_t)n);
        }
        free(ioBuf);
        if (status == K93_MP_OK) status = k93r_multipart_finish(parser);
        BOOL mpOK = (status == K93_MP_DONE && k93_multipart_files_completed(parser) > 0);
        k93_multipart_destroy(parser);

        if (!mpOK || stagedFiles.count == 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request",
                           @"Invalid or unsupported dictionary file (.ifo, .idx, .idx.gz, .dict, .dict.dz, .syn required)");
            return;
        }
    } else {
        NSString *rawName = headers[@"x-k93-filename"];
        NSString *safeName = [K93WiFiServer sanitizeDictionaryFilename:rawName];
        if (!safeName) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request",
                           @"Invalid or unsafe X-K93-Filename (.ifo, .idx, .idx.gz, .dict, .dict.dz, .syn required)");
            return;
        }

        NSString *stagedPath = [tmpDir stringByAppendingPathComponent:safeName];
        int outFD = open(stagedPath.UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (outFD < 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Could not write staged dictionary file");
            return;
        }
        long long remaining = contentLength;
        BOOL writeOK = YES;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            if (write(outFD, initialBody, take) != (ssize_t)take) writeOK = NO;
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && writeOK && remaining > 0) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; writeOK = NO; break; }
            if (n == 0) break;
            if (write(outFD, ioBuf, (size_t)n) != n) { writeOK = NO; break; }
            remaining -= n;
        }
        free(ioBuf);
        close(outFD);

        if (!writeOK || remaining != 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request", @"Dictionary file upload incomplete");
            return;
        }
        [stagedFiles addObject:@{
            @"filename": safeName,
            @"path": stagedPath,
            @"bytes": @(contentLength)
        }];
    }

    K93StarDictManager *mgr = [self activeStarDictManager];
    NSString *dictsDir = mgr.dictionariesDirectory;
    if (dictsDir.length == 0) {
        dictsDir = [K93StarDictManager defaultDictionariesDirectory];
    }
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:dictsDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create dictionaries directory");
        return;
    }

    NSString *stdDictsDir = [dictsDir stringByStandardizingPath];
    NSString *dictsPrefix = [stdDictsDir hasSuffix:@"/"] ? stdDictsDir : [stdDictsDir stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *uploadedNames = [NSMutableArray arrayWithCapacity:stagedFiles.count];

    for (NSDictionary *entry in stagedFiles) {
        NSString *safeName = [K93WiFiServer sanitizeDictionaryFilename:entry[@"filename"]];
        NSString *srcPath = entry[@"path"];
        if (!safeName || srcPath.length == 0 || ![fm fileExistsAtPath:srcPath]) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request", @"Unsafe or unsupported dictionary filename");
            return;
        }
        NSString *destPath = [[dictsDir stringByAppendingPathComponent:safeName] stringByStandardizingPath];
        if (![destPath hasPrefix:dictsPrefix]) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request", @"Path traversal rejected");
            return;
        }
        [fm removeItemAtPath:destPath error:nil];
        NSError *mvErr = nil;
        if (![fm moveItemAtPath:srcPath toPath:destPath error:&mvErr]) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to save dictionary file");
            return;
        }
        [uploadedNames addObject:safeName];
    }

    [fm removeItemAtPath:tmpDir error:nil];
    [mgr reloadDictionariesSync];

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"uploaded": uploadedNames,
        @"dictsDir": dictsDir,
        @"totalResidentBytes": @([mgr totalResidentBytes]),
        @"dictionaries": [mgr dictionariesJSONArray] ?: @[]
    });
}

- (void)handleDeleteDictFD:(int)fd
                  basename:(nullable NSString *)basename
               queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    NSString *target = basename.length > 0 ? basename : queryParams[@"basename"];
    NSString *safeBase = [K93WiFiServer sanitizeDictionaryBasename:target];
    if (!safeBase) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid or unsafe dictionary basename");
        return;
    }

    K93StarDictManager *mgr = [self activeStarDictManager];
    NSError *err = nil;
    if (![mgr deleteDictionaryWithBasename:safeBase error:&err]) {
        k93_send_error(fd, 404, "Not Found", err.localizedDescription ?: @"Dictionary not found");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"deleted": safeBase,
        @"totalResidentBytes": @([mgr totalResidentBytes]),
        @"dictionaries": [mgr dictionariesJSONArray] ?: @[]
    });
}

#pragma mark - Reading Stats Endpoints (/api/stats, /api/stats/reset, /api/stats/day/:date)

+ (BOOL)isValidISODateString:(nullable NSString *)dateStr {
    if (!dateStr || dateStr.length != 10) return NO;
    const char *s = dateStr.UTF8String;
    if (!s || strlen(s) != 10) return NO;
    if (s[4] != '-' || s[7] != '-') return NO;
    for (int i = 0; i < 10; i++) {
        if (i == 4 || i == 7) continue;
        if (s[i] < '0' || s[i] > '9') return NO;
    }
    int year = (s[0] - '0') * 1000 + (s[1] - '0') * 100 + (s[2] - '0') * 10 + (s[3] - '0');
    int month = (s[5] - '0') * 10 + (s[6] - '0');
    int day = (s[8] - '0') * 10 + (s[9] - '0');
    if (year < 1970 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 31) {
        return NO;
    }
    return YES;
}

- (void)handleGetStatsFD:(int)fd queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    (void)queryParams;
    K93Database *db = [self activeDatabase];
    K93ReadingStatsSummary *summary = [db readingStatsSummary];
    NSMutableDictionary *payload = summary
        ? [[summary toJSONDictionary] mutableCopy]
        : [@{
            @"todayMinutes": @(0),
            @"last7DaysMinutes": @(0),
            @"totalMinutes": @(0),
            @"currentStreakDays": @(0),
            @"longestStreakDays": @(0),
            @"booksFinished": @(0),
            @"daily": @[],
            @"topBooks": @[]
        } mutableCopy];
    NSArray<K93DailyReadingBucket *> *history = [db dailyReadingStatEntriesWithLimit:90] ?: @[];
    NSMutableArray<NSDictionary *> *histJSON = [NSMutableArray arrayWithCapacity:history.count];
    for (K93DailyReadingBucket *b in history) {
        [histJSON addObject:[b toJSONDictionary]];
    }
    payload[@"dailyHistory"] = histJSON;
    payload[@"ok"] = @YES;
    k93_send_json_obj(fd, 200, "OK", payload);
}

- (void)handleResetStatsFD:(int)fd
                   headers:(NSDictionary<NSString *, NSString *> *)headers
               initialBody:(const uint8_t *)initialBody
            initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    K93Database *db = [self activeDatabase];
    id rawBookId = body[@"bookId"] ?: body[@"book_id"];
    int64_t bookId = 0;
    if ([rawBookId isKindOfClass:[NSNumber class]]) {
        bookId = [(NSNumber *)rawBookId longLongValue];
    } else if ([rawBookId isKindOfClass:[NSString class]]) {
        bookId = [(NSString *)rawBookId longLongValue];
    }

    if (bookId > 0) {
        if (![db resetReadingStatsForBookId:bookId]) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to reset reading stats for book");
            return;
        }
        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"scope": @"book",
            @"bookId": @(bookId)
        });
        return;
    }

    if (![db resetAllReadingStats]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to reset all reading stats");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"scope": @"all"
    });
}

- (void)handleDeleteStatsDayFD:(int)fd isoDate:(NSString *)rawDate {
    NSString *decoded = [[rawDate stringByRemovingPercentEncoding] ?: rawDate
                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![K93WiFiServer isValidISODateString:decoded]) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid ISO date (expected YYYY-MM-DD)");
        return;
    }
    if (![[self activeDatabase] deleteReadingStatsForISODate:decoded]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to delete reading stats for date");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"deletedDate": decoded
    });
}

#pragma mark - Custom Fonts & Curated Static Google Fonts (/api/fonts, /api/fonts/import)

+ (NSArray<NSDictionary<NSString *, id> *> *)curatedStaticFontCatalog {
    static NSArray<NSDictionary<NSString *, id> *> *sCatalog = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sCatalog = @[
            @{
                @"id": @"ptserif",
                @"name": @"PT Serif",
                @"category": @"Serif",
                @"scripts": @"Latin / Cyrillic / Polish",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptserif/PT_Serif-Web-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptserif/PT_Serif-Web-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptserif/PT_Serif-Web-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptserif/PT_Serif-Web-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"ibmplexserif",
                @"name": @"IBM Plex Serif",
                @"category": @"Editorial Serif",
                @"scripts": @"Latin / Polish",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexserif/IBMPlexSerif-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexserif/IBMPlexSerif-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexserif/IBMPlexSerif-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexserif/IBMPlexSerif-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"gentiumbookplus",
                @"name": @"Gentium Book Plus",
                @"category": @"Book Serif",
                @"scripts": @"Latin / Cyrillic / Greek",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/gentiumbookplus/GentiumBookPlus-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/gentiumbookplus/GentiumBookPlus-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/gentiumbookplus/GentiumBookPlus-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/gentiumbookplus/GentiumBookPlus-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"spectral",
                @"name": @"Spectral",
                @"category": @"Screen Serif",
                @"scripts": @"Latin / Cyrillic / Polish",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/spectral/Spectral-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/spectral/Spectral-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/spectral/Spectral-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/spectral/Spectral-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"crimsontext",
                @"name": @"Crimson Text",
                @"category": @"Old-Style Serif",
                @"scripts": @"Latin",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/crimsontext/CrimsonText-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/crimsontext/CrimsonText-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/crimsontext/CrimsonText-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/crimsontext/CrimsonText-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"ptsans",
                @"name": @"PT Sans",
                @"category": @"Humanist Sans",
                @"scripts": @"Latin / Cyrillic / Polish",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptsans/PT_Sans-Web-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptsans/PT_Sans-Web-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptsans/PT_Sans-Web-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptsans/PT_Sans-Web-BoldItalic.ttf"
                ]
            }
        ];
    });
    return sCatalog;
}

- (void)handleGetFontsFD:(int)fd {
    NSArray<K93CustomFontRecord *> *records = [K93FontManager installedCustomFontRecords];
    NSSet<NSURL *> *regSet = [NSSet setWithArray:[K93FontManager registeredCustomFontURLs]];
    NSArray<NSString *> *customFams = [K93FontManager customFontFamilies] ?: @[];
    NSMutableSet<NSString *> *installedLower = [NSMutableSet setWithCapacity:customFams.count];
    for (NSString *cf in customFams) {
        [installedLower addObject:cf.lowercaseString];
    }

    NSMutableArray<NSDictionary *> *arr = [NSMutableArray arrayWithCapacity:records.count];
    for (K93CustomFontRecord *r in records) {
        NSURL *u = r.filePath.length > 0 ? [[NSURL fileURLWithPath:r.filePath] URLByStandardizingPath] : nil;
        [arr addObject:@{
            @"id": @(r.fontId),
            @"familyName": r.familyName ?: @"",
            @"styleName": r.styleName ?: @"Regular",
            @"postscriptName": r.postscriptName ?: @"",
            @"fileName": r.filePath.lastPathComponent ?: @"",
            @"fileSize": @(r.fileSize),
            @"addedAt": @(r.addedAt),
            @"registered": @(u != nil && [regSet containsObject:u])
        }];
    }

    NSArray<NSDictionary<NSString *, id> *> *catalog = [K93WiFiServer curatedStaticFontCatalog];
    NSMutableArray<NSDictionary *> *curatedOut = [NSMutableArray arrayWithCapacity:catalog.count];
    for (NSDictionary *entry in catalog) {
        NSString *name = entry[@"name"] ?: @"";
        NSArray *urls = entry[@"urls"];
        [curatedOut addObject:@{
            @"id": entry[@"id"] ?: @"",
            @"name": name,
            @"category": entry[@"category"] ?: @"",
            @"scripts": entry[@"scripts"] ?: @"",
            @"license": entry[@"license"] ?: @"OFL",
            @"weightsCount": @(urls.count),
            @"installed": @([installedLower containsObject:name.lowercaseString])
        }];
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"activeCustomFamily": [K93FontManager activeCustomFontFamily] ?: @"",
        @"bundled": [K93FontManager bundledFontFamilies] ?: @[],
        @"customFamilies": customFams,
        @"fonts": arr,
        @"curatedCatalog": curatedOut
    });
}

- (void)handleImportCuratedFontFD:(int)fd
                          headers:(NSDictionary<NSString *, NSString *> *)headers
                      initialBody:(const uint8_t *)initialBody
                   initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *fontId = [body[@"id"] isKindOfClass:[NSString class]]
        ? [[body[@"id"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString]
        : @"";
    NSString *directURL = [body[@"url"] isKindOfClass:[NSString class]]
        ? [body[@"url"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";

    NSArray<NSString *> *urlsToFetch = nil;
    NSString *displayFamily = @"";

    if (fontId.length > 0) {
        for (NSDictionary *entry in [K93WiFiServer curatedStaticFontCatalog]) {
            if ([entry[@"id"] isEqualToString:fontId]) {
                urlsToFetch = entry[@"urls"];
                displayFamily = entry[@"name"] ?: fontId;
                break;
            }
        }
        if (urlsToFetch.count == 0) {
            k93_send_error(fd, 400, "Bad Request", @"Unknown curated font id");
            return;
        }
    } else if (directURL.length > 0) {
        NSString *lower = directURL.lowercaseString;
        BOOL allowedPrefix = [directURL hasPrefix:@"https://raw.githubusercontent.com/google/fonts/"];
        BOOL allowedExt = ([lower hasSuffix:@".ttf"] || [lower hasSuffix:@".otf"]);
        if (!allowedPrefix || !allowedExt ||
            [directURL rangeOfString:@".."].location != NSNotFound ||
            [directURL rangeOfString:@"?"].location != NSNotFound) {
            k93_send_error(fd, 400, "Bad Request", @"Only verified static .ttf/.otf files from raw.githubusercontent.com/google/fonts/ are allowed");
            return;
        }
        urlsToFetch = @[directURL];
        displayFamily = directURL.lastPathComponent;
    } else {
        k93_send_error(fd, 400, "Bad Request", @"Provide curated font id or allowed static font url");
        return;
    }

    struct timeval tv;
    tv.tv_sec = 180;
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_gfont_%d_%u", getpid(), arc4random()]];
    if (![fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create temp font directory");
        return;
    }

    NSMutableArray<NSDictionary *> *installed = [NSMutableArray array];
    NSString *firstError = nil;
    int firstStatusCode = 502;

    for (NSString *urlStr in urlsToFetch) {
        NSString *fname = urlStr.lastPathComponent ?: @"font.ttf";
        NSString *stagedPath = [tmpDir stringByAppendingPathComponent:fname];
        [fm removeItemAtPath:stagedPath error:nil];

        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block BOOL dlOK = NO;
        __block NSInteger httpCode = 0;
        __block NSError *dlErr = nil;

        [[K93HTTPClient sharedClient] downloadURLString:urlStr
                                             toFilePath:stagedPath
                                                headers:nil
                                               progress:nil
                                             completion:^(BOOL success, NSInteger statusCode, NSError * _Nullable error) {
            dlOK = success;
            httpCode = statusCode;
            dlErr = error;
            dispatch_semaphore_signal(sem);
        }];

        long waitRes = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45.0 * NSEC_PER_SEC)));
        if (waitRes != 0 || !dlOK || ![fm fileExistsAtPath:stagedPath]) {
            if (!firstError) {
                firstError = dlErr.localizedDescription ?:
                    [NSString stringWithFormat:@"Failed to download %@ (HTTP %ld)", fname, (long)httpCode];
                firstStatusCode = (waitRes != 0) ? 504 : 502;
            }
            [fm removeItemAtPath:stagedPath error:nil];
            continue;
        }

        /* Strict K93SFNTValidator check before installation (rejects variable fvar / WOFF / WOFF2). */
        k93_sfnt_info_t sfntInfo;
        char errBuf[256];
        memset(&sfntInfo, 0, sizeof(sfntInfo));
        errBuf[0] = '\0';
        k93_sfnt_status_t valSt = k93_sfnt_validate_file(stagedPath.UTF8String, &sfntInfo, errBuf, sizeof(errBuf));
        if (valSt != K93_SFNT_OK) {
            if (!firstError) {
                firstError = errBuf[0] ? [NSString stringWithUTF8String:errBuf] : @"Rejected non-static or corrupt font file";
                firstStatusCode = 400;
            }
            [fm removeItemAtPath:stagedPath error:nil];
            continue;
        }

        NSError *installErr = nil;
        K93CustomFontRecord *saved = [K93FontManager installCustomFontFromPath:stagedPath
                                                              originalFilename:fname
                                                                         error:&installErr];
        [fm removeItemAtPath:stagedPath error:nil];
        if (!saved) {
            if (!firstError) {
                firstError = installErr.localizedDescription ?: @"Font installation rejected";
                firstStatusCode = 400;
            }
            continue;
        }

        [installed addObject:@{
            @"id": @(saved.fontId),
            @"familyName": saved.familyName ?: @"",
            @"styleName": saved.styleName ?: @"Regular",
            @"postscriptName": saved.postscriptName ?: @"",
            @"fileSize": @(saved.fileSize)
        }];
    }

    [fm removeItemAtPath:tmpDir error:nil];

    if (installed.count == 0) {
        const char *stText = (firstStatusCode == 400) ? "Bad Request" :
                             (firstStatusCode == 504) ? "Gateway Timeout" : "Bad Gateway";
        k93_send_error(fd, firstStatusCode, stText, firstError ?: @"Unable to import static font");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"familyName": displayFamily,
        @"installedCount": @(installed.count),
        @"installed": installed
    });
}

- (void)handleUploadFontFD:(int)fd
                   headers:(NSDictionary<NSString *, NSString *> *)headers
               initialBody:(const uint8_t *)initialBody
            initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    uint64_t parsedCL = 0;
    if (!k93_parse_content_length(clStr, &parsedCL) || parsedCL == 0 || parsedCL > (uint64_t)K93_HTTP_MAX_FONT_BYTES) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid font upload size (max 32 MB)");
        return;
    }
    long long contentLength = (long long)parsedCL;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_font_%d_%u", getpid(), arc4random()]];
    if (![fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create font staging directory");
        return;
    }

    NSString *stagedPath = nil;
    NSString *origFilename = nil;
    NSString *ct = headers[@"content-type"] ?: @"";
    char boundary[K93_MULTIPART_MAX_BOUNDARY];

    if (k93r_multipart_extract_boundary(ct.UTF8String, boundary, sizeof(boundary)) == K93_MP_OK) {
        k93_multipart_parser_t *parser = k93_multipart_create(boundary, tmpDir.UTF8String, NULL);
        if (!parser) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Font multipart parser init failed");
            return;
        }
        k93_mp_status_t status = K93_MP_OK;
        long long remaining = contentLength;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            status = k93r_multipart_feed(parser, initialBody, take);
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && remaining > 0 && status == K93_MP_OK) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; status = K93_MP_ERR_IO; break; }
            if (n == 0) break;
            remaining -= n;
            status = k93r_multipart_feed(parser, ioBuf, (size_t)n);
        }
        free(ioBuf);
        if (status == K93_MP_OK) status = k93r_multipart_finish(parser);
        if (status == K93_MP_DONE && k93_multipart_files_completed(parser) > 0) {
            const char *saved = k93_multipart_last_saved_path(parser);
            const char *fname = k93_multipart_last_filename(parser);
            if (saved && saved[0]) stagedPath = [NSString stringWithUTF8String:saved];
            if (fname && fname[0]) origFilename = [NSString stringWithUTF8String:fname];
        }
        k93_multipart_destroy(parser);
    } else {
        origFilename = [K93WiFiServer sanitizeFontFilename:headers[@"x-k93-filename"]] ?: @"upload.ttf";
        stagedPath = [tmpDir stringByAppendingPathComponent:@"upload.font"];
        int outFD = open(stagedPath.UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (outFD < 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Could not write staged font file");
            return;
        }
        long long remaining = contentLength;
        BOOL writeOK = YES;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            if (write(outFD, initialBody, take) != (ssize_t)take) writeOK = NO;
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && writeOK && remaining > 0) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; writeOK = NO; break; }
            if (n == 0) break;
            if (write(outFD, ioBuf, (size_t)n) != n) { writeOK = NO; break; }
            remaining -= n;
        }
        free(ioBuf);
        close(outFD);
        if (!writeOK || remaining != 0) stagedPath = nil;
    }

    if (!stagedPath || ![fm fileExistsAtPath:stagedPath]) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 400, "Bad Request", @"Font upload incomplete");
        return;
    }

    NSError *installErr = nil;
    K93CustomFontRecord *saved = [K93FontManager installCustomFontFromPath:stagedPath
                                                          originalFilename:origFilename
                                                                     error:&installErr];
    [fm removeItemAtPath:tmpDir error:nil];

    if (!saved) {
        NSString *msg = installErr.localizedDescription ?: @"Invalid font file (static .ttf or .otf required)";
        k93_send_error(fd, 400, "Bad Request", msg);
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"font": @{
            @"id": @(saved.fontId),
            @"familyName": saved.familyName ?: @"",
            @"styleName": saved.styleName ?: @"Regular",
            @"postscriptName": saved.postscriptName ?: @"",
            @"fileName": saved.filePath.lastPathComponent ?: @"",
            @"fileSize": @(saved.fileSize),
            @"addedAt": @(saved.addedAt)
        }
    });
}

- (void)handleDeleteFontFD:(int)fd
                identifier:(nullable NSString *)identifier
               queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    NSString *target = identifier.length > 0 ? identifier : (queryParams[@"id"] ?: queryParams[@"postscript"]);
    target = [target stringByRemovingPercentEncoding] ?: target;
    if (target.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"Missing font id or postscript name");
        return;
    }

    NSError *err = nil;
    BOOL deleted = NO;
    if (k93_is_ascii_digits(target, 18) && [target longLongValue] > 0) {
        deleted = [K93FontManager deleteCustomFontWithId:[target longLongValue] error:&err];
    } else {
        deleted = [K93FontManager deleteCustomFontWithPostScriptName:target error:&err];
    }

    if (!deleted) {
        k93_send_error(fd, 404, "Not Found", err.localizedDescription ?: @"Custom font not found");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"deleted": target});
}

- (void)handleDeleteBookFD:(int)fd encodedName:(NSString *)encodedName {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"unsupported or unsafe filename");
        return;
    }

    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    if (![self isFilePathStrictlyInsideLibraryRoot:fullPath]) {
        k93_send_error(fd, 403, "Forbidden", @"unsupported or unsafe filename");
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:fullPath]) {
        k93_send_error(fd, 404, "Not Found", @"book not found");
        return;
    }

    NSError *rmErr = nil;
    if (![fm removeItemAtPath:fullPath error:&rmErr]) {
        k93_send_error(fd, 500, "Internal Server Error", @"delete failed");
        return;
    }

    [[self activeDatabase] deleteBookAtPath:fullPath];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"deleted": safeName});

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        K93WiFiServerChangeBlock cb = strongSelf.onBooksChanged;
        if (cb) cb(nil);
        id<K93WiFiServerDelegate> del = strongSelf.delegate;
        if ([del respondsToSelector:@selector(wifiServer:didDeleteFile:)]) {
            [del wifiServer:strongSelf didDeleteFile:safeName];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerDidDeleteFileNotification
                                                            object:strongSelf
                                                          userInfo:@{K93WiFiServerFilenameKey: safeName}];
    });
}

#pragma mark - Bookmarks & Notes Endpoints

- (NSDictionary *)collectBookmarksAndHighlightsFilteredBy:(nullable NSString *)query {
    K93Database *db = [self activeDatabase];
    NSArray<K93Book *> *books = [db allBooksSortedBy:K93SortOrderTitle searchQuery:nil];
    NSMutableDictionary<NSNumber *, K93Book *> *bookById = [NSMutableDictionary dictionary];
    for (K93Book *b in books) {
        bookById[@(b.bookId)] = b;
    }

    NSString *lq = query.length > 0 ? query.lowercaseString : nil;
    NSMutableArray<NSDictionary *> *bmOut = [NSMutableArray array];
    for (K93Bookmark *bm in [db allBookmarks]) {
        K93Book *bk = bookById[@(bm.bookId)];
        NSString *bTitle = bk.title.length > 0 ? bk.title : (bk.fileName ?: @"Unknown Book");
        NSString *bAuthor = bk.author ?: @"";
        if (lq) {
            NSString *hay = [[NSString stringWithFormat:@"%@ %@ %@ %@", bTitle, bAuthor, bm.label ?: @"", bm.excerpt ?: @""] lowercaseString];
            if ([hay rangeOfString:lq].location == NSNotFound) continue;
        }
        [bmOut addObject:@{
            @"id": @(bm.bookmarkId),
            @"bookId": @(bm.bookId),
            @"bookTitle": bTitle,
            @"bookAuthor": bAuthor,
            @"bookFileName": bk.fileName ?: @"",
            @"pageIndex": @(bm.pageIndex),
            @"chapterIndex": @(bm.chapterIndex),
            @"label": bm.label ?: @"",
            @"excerpt": bm.excerpt ?: @"",
            @"createdAt": @(bm.createdAt)
        }];
    }

    NSMutableArray<NSDictionary *> *hlOut = [NSMutableArray array];
    for (K93Highlight *hl in [db allHighlights]) {
        K93Book *bk = bookById[@(hl.bookId)];
        NSString *bTitle = bk.title.length > 0 ? bk.title : (bk.fileName ?: @"Unknown Book");
        NSString *bAuthor = bk.author ?: @"";
        if (lq) {
            NSString *hay = [[NSString stringWithFormat:@"%@ %@ %@ %@", bTitle, bAuthor, hl.selectedText ?: @"", hl.note ?: @""] lowercaseString];
            if ([hay rangeOfString:lq].location == NSNotFound) continue;
        }
        [hlOut addObject:@{
            @"id": @(hl.highlightId),
            @"bookId": @(hl.bookId),
            @"bookTitle": bTitle,
            @"bookAuthor": bAuthor,
            @"bookFileName": bk.fileName ?: @"",
            @"pageIndex": @(hl.pageIndex),
            @"chapterIndex": @(hl.chapterIndex),
            @"selectedText": hl.selectedText ?: @"",
            @"note": hl.note ?: @"",
            @"colorHex": hl.colorHex ?: @"#FFE58F",
            @"createdAt": @(hl.createdAt)
        }];
    }

    NSMutableArray<NSDictionary *> *anOut = [NSMutableArray array];
    for (K93AudioNote *an in [db allAudioNotes]) {
        K93Book *bk = bookById[@(an.bookId)];
        NSString *bTitle = bk.title.length > 0 ? bk.title : (bk.fileName ?: @"Unknown Audiobook");
        NSString *bAuthor = bk.author ?: @"";
        NSString *locStr = K93FormatDurationSeconds(an.timestampSeconds);
        if (an.chapterTitle.length > 0) {
            locStr = [NSString stringWithFormat:@"%@ (%@)", locStr, an.chapterTitle];
        }
        if (lq) {
            NSString *hay = [[NSString stringWithFormat:@"%@ %@ %@ %@", bTitle, bAuthor, an.note ?: @"", locStr] lowercaseString];
            if ([hay rangeOfString:lq].location == NSNotFound) continue;
        }
        [anOut addObject:@{
            @"id": @(an.noteId),
            @"bookId": @(an.bookId),
            @"bookTitle": bTitle,
            @"bookAuthor": bAuthor,
            @"bookFileName": bk.fileName ?: @"",
            @"timestampSec": @(an.timestampSeconds),
            @"chapterIndex": @(an.chapterIndex),
            @"chapterTitle": an.chapterTitle ?: @"",
            @"location": locStr,
            @"note": an.note ?: @"",
            @"createdAt": @(an.createdAt)
        }];
    }

    return @{
        @"ok": @YES,
        @"bookmarks": bmOut,
        @"highlights": hlOut,
        @"audioNotes": anOut
    };
}

- (void)handleGetBookmarksFD:(int)fd query:(nullable NSString *)query {
    k93_send_json_obj(fd, 200, "OK", [self collectBookmarksAndHighlightsFilteredBy:query]);
}

- (void)handleExportHighlightsFD:(int)fd format:(nullable NSString *)format {
    NSString *fmt = format.lowercaseString.length > 0 ? format.lowercaseString : @"json";
    NSArray<K93ExportableNote *> *notes = [[self activeDatabase] allExportableNotesAndHighlights] ?: @[];
    double nowEpoch = [[NSDate date] timeIntervalSince1970];

    if ([fmt isEqualToString:@"json"]) {
        NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:notes.count];
        for (K93ExportableNote *n in notes) {
            [items addObject:@{
                @"kind": (n.kind == K93ExportableNoteKindAudioNote) ? @"audio_note" : @"highlight",
                @"id": @(n.recordId),
                @"bookId": @(n.bookId),
                @"title": n.bookTitle ?: @"",
                @"author": n.bookAuthor ?: @"",
                @"format": n.bookFormat ?: @"",
                @"quote": n.quoteText ?: @"",
                @"note": n.noteText ?: @"",
                @"location": n.location ?: @"",
                @"color": n.colorHex ?: @"",
                @"pageIndex": @(n.pageIndex),
                @"chapterIndex": @(n.chapterIndex),
                @"timestampSeconds": @(n.timestampSeconds),
                @"createdAt": @(n.createdAt),
                @"date": n.createdISODate ?: K93FormatISODate(n.createdAt),
                @"timestamp": n.createdISOTimestamp ?: K93FormatISOTimestamp(n.createdAt)
            }];
        }
        NSArray<K93PageDrawing *> *allDrw = [[self activeDatabase] allDrawings] ?: @[];
        NSMutableArray<NSDictionary *> *drwOut = [NSMutableArray arrayWithCapacity:allDrw.count];
        for (K93PageDrawing *d in allDrw) {
            NSDictionary *dj = [d toJSONDictionary];
            if (dj) [drwOut addObject:dj];
        }
        NSDictionary *payload = @{
            @"ok": @YES,
            @"exportedAt": K93FormatISOTimestamp(nowEpoch),
            @"count": @(items.count),
            @"items": items,
            @"drawingCount": @(drwOut.count),
            @"page_drawings": drwOut
        };
        NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingPrettyPrinted error:nil] ?: [NSData data];
        k93_send_response_extra(fd, 200, "OK",
                                "application/json; charset=utf-8",
                                "Content-Disposition: attachment; filename=\"K93Reader-Highlights.json\"\r\n",
                                json.bytes, json.length);
        return;
    }

    if ([fmt isEqualToString:@"readwise_csv"]) {
        size_t count = notes.count;
        k93_export_entry_t *cEntries = count > 0 ? (k93_export_entry_t *)calloc(count, sizeof(k93_export_entry_t)) : NULL;
        if (count > 0 && !cEntries) {
            k93_send_error(fd, 500, "Internal Server Error", @"Out of memory");
            return;
        }
        for (size_t i = 0; i < count; i++) {
            K93ExportableNote *n = notes[i];
            cEntries[i].book_title = n.bookTitle.UTF8String;
            cEntries[i].book_author = n.bookAuthor.UTF8String;
            cEntries[i].book_format = n.bookFormat.UTF8String;
            cEntries[i].quote = n.quoteText.UTF8String;
            cEntries[i].note = n.noteText.UTF8String;
            cEntries[i].location = n.location.UTF8String;
            cEntries[i].color = n.colorHex.UTF8String;
            cEntries[i].url = "";
            cEntries[i].created_at = n.createdAt;
            cEntries[i].is_audio_note = (n.kind == K93ExportableNoteKindAudioNote);
        }
        size_t csvLen = 0;
        char *csvBuf = k93_export_format_readwise_csv(cEntries, count, &csvLen);
        free(cEntries);
        if (!csvBuf) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to format Readwise CSV");
            return;
        }
        k93_send_response_extra(fd, 200, "OK",
                                "text/csv; charset=utf-8",
                                "Content-Disposition: attachment; filename=\"K93Reader-Readwise.csv\"\r\n",
                                csvBuf, csvLen);
        free(csvBuf);
        return;
    }

    if ([fmt isEqualToString:@"obsidian_zip"]) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_obsidian_%d_%u", getpid(), arc4random()]];
        [fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *zipPath = [tmpDir stringByAppendingPathComponent:@"K93Reader-Obsidian.zip"];

        mz_zip_archive zip;
        memset(&zip, 0, sizeof(zip));
        if (!mz_zip_writer_init_file(&zip, zipPath.UTF8String, 0)) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to initialize Obsidian ZIP");
            return;
        }

        NSMutableArray<NSNumber *> *orderedBookIds = [NSMutableArray array];
        NSMutableDictionary<NSNumber *, NSMutableArray<K93ExportableNote *> *> *byBook = [NSMutableDictionary dictionary];
        for (K93ExportableNote *n in notes) {
            NSNumber *key = @(n.bookId);
            NSMutableArray<K93ExportableNote *> *arr = byBook[key];
            if (!arr) {
                arr = [NSMutableArray array];
                byBook[key] = arr;
                [orderedBookIds addObject:key];
            }
            [arr addObject:n];
        }

        BOOL zipOK = YES;
        if (orderedBookIds.count == 0) {
            size_t mdLen = 0;
            char *emptyMd = k93_export_format_obsidian_md("K93Reader Highlights", "K93Reader", "ARCHIVE",
                                                          nowEpoch, NULL, 0, &mdLen);
            if (emptyMd) {
                zipOK = zipOK && mz_zip_writer_add_mem(&zip, "K93Reader-Highlights.md",
                                                       emptyMd, mdLen, MZ_DEFAULT_COMPRESSION);
                free(emptyMd);
            }
        } else {
            NSMutableSet<NSString *> *usedNames = [NSMutableSet set];
            for (NSNumber *bookKey in orderedBookIds) {
                NSArray<K93ExportableNote *> *bookNotes = byBook[bookKey];
                K93ExportableNote *first = bookNotes.firstObject;
                NSString *bTitle = first.bookTitle.length > 0 ? first.bookTitle : @"Untitled";
                NSString *bAuthor = first.bookAuthor ?: @"";
                NSString *bFormat = first.bookFormat ?: @"BOOK";

                size_t cnt = bookNotes.count;
                k93_export_entry_t *cEntries = cnt > 0 ? (k93_export_entry_t *)calloc(cnt, sizeof(k93_export_entry_t)) : NULL;
                if (cnt > 0 && !cEntries) {
                    zipOK = NO;
                    break;
                }
                for (size_t i = 0; i < cnt; i++) {
                    K93ExportableNote *n = bookNotes[i];
                    cEntries[i].book_title = n.bookTitle.UTF8String;
                    cEntries[i].book_author = n.bookAuthor.UTF8String;
                    cEntries[i].book_format = n.bookFormat.UTF8String;
                    cEntries[i].quote = n.quoteText.UTF8String;
                    cEntries[i].note = n.noteText.UTF8String;
                    cEntries[i].location = n.location.UTF8String;
                    cEntries[i].color = n.colorHex.UTF8String;
                    cEntries[i].url = "";
                    cEntries[i].created_at = n.createdAt;
                    cEntries[i].is_audio_note = (n.kind == K93ExportableNoteKindAudioNote);
                }

                size_t mdLen = 0;
                char *mdBuf = k93_export_format_obsidian_md(bTitle.UTF8String,
                                                            bAuthor.UTF8String,
                                                            bFormat.UTF8String,
                                                            nowEpoch,
                                                            cEntries,
                                                            cnt,
                                                            &mdLen);
                free(cEntries);
                if (!mdBuf) {
                    zipOK = NO;
                    break;
                }

                char fnameBuf[128];
                k93_export_obsidian_filename(bTitle.UTF8String, fnameBuf, sizeof(fnameBuf));
                NSString *candidate = [NSString stringWithUTF8String:fnameBuf] ?: @"Untitled.md";
                NSString *finalName = candidate;
                NSUInteger suffix = 2;
                while ([usedNames containsObject:finalName.lowercaseString]) {
                    NSString *base = [candidate stringByDeletingPathExtension];
                    finalName = [NSString stringWithFormat:@"%@_%lu.md", base, (unsigned long)suffix++];
                }
                [usedNames addObject:finalName.lowercaseString];

                zipOK = zipOK && mz_zip_writer_add_mem(&zip, finalName.UTF8String,
                                                       mdBuf, mdLen, MZ_DEFAULT_COMPRESSION);
                free(mdBuf);
                if (!zipOK) break;
            }
        }

        zipOK = zipOK && mz_zip_writer_finalize_archive(&zip);
        mz_zip_writer_end(&zip);

        if (!zipOK) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to write Obsidian ZIP archive");
            return;
        }

        k93_stream_file_fd(fd, zipPath, "application/zip", @"K93Reader-Obsidian.zip");
        [fm removeItemAtPath:tmpDir error:nil];
        return;
    }

    k93_send_error(fd, 400, "Bad Request", @"Unsupported export format. Use obsidian_zip, readwise_csv, or json.");
}

- (void)handleExportBookmarksFD:(int)fd format:(nullable NSString *)format {
    NSDictionary *data = [self collectBookmarksAndHighlightsFilteredBy:nil];
    NSString *fmt = format.lowercaseString ?: @"md";
    if ([fmt isEqualToString:@"json"]) {
        NSData *json = [NSJSONSerialization dataWithJSONObject:data options:NSJSONWritingPrettyPrinted error:nil] ?: [NSData data];
        k93_send_response_extra(fd, 200, "OK",
                                "application/json; charset=utf-8",
                                "Content-Disposition: attachment; filename=\"K93Reader-Bookmarks-Notes.json\"\r\n",
                                json.bytes, json.length);
        return;
    }

    NSMutableString *md = [NSMutableString stringWithString:@"# K93Reader Bookmarks and Notes\n\n"];
    NSArray<NSDictionary *> *highlights = data[@"highlights"];
    NSArray<NSDictionary *> *bookmarks = data[@"bookmarks"];

    [md appendFormat:@"## Highlights and Notes (%lu)\n\n", (unsigned long)highlights.count];
    if (highlights.count == 0) {
        [md appendString:@"No highlights recorded.\n\n"];
    } else {
        for (NSDictionary *h in highlights) {
            NSString *author = [h[@"bookAuthor"] length] > 0 ? [NSString stringWithFormat:@" (%@)", h[@"bookAuthor"]] : @"";
            [md appendFormat:@"### %@%@ - Page %ld\n\n",
             h[@"bookTitle"], author, (long)([h[@"pageIndex"] integerValue] + 1)];
            [md appendFormat:@"> %@\n\n", h[@"selectedText"] ?: @""];
            if ([h[@"note"] length] > 0) {
                [md appendFormat:@"Note: %@\n\n", h[@"note"]];
            }
        }
    }

    [md appendFormat:@"## Bookmarks (%lu)\n\n", (unsigned long)bookmarks.count];
    if (bookmarks.count == 0) {
        [md appendString:@"No bookmarks recorded.\n"];
    } else {
        for (NSDictionary *b in bookmarks) {
            [md appendFormat:@"- **%@** (Page %ld): %@\n",
             b[@"bookTitle"], (long)([b[@"pageIndex"] integerValue] + 1),
             [b[@"label"] length] > 0 ? b[@"label"] : @"Bookmark"];
            if ([b[@"excerpt"] length] > 0) {
                [md appendFormat:@"  Excerpt: %@\n", b[@"excerpt"]];
            }
        }
    }

    NSData *mdData = [md dataUsingEncoding:NSUTF8StringEncoding];
    k93_send_response_extra(fd, 200, "OK",
                            "text/markdown; charset=utf-8",
                            "Content-Disposition: attachment; filename=\"K93Reader-Bookmarks-Notes.md\"\r\n",
                            mdData.bytes, mdData.length);
}

#pragma mark - OPDS & KOReader Sync Endpoints

- (void)handleGetOPDSFD:(int)fd {
    NSArray<K93OPDSCatalog *> *cats = [[K93OPDSClient sharedClient] savedCatalogs];
    NSMutableArray<NSDictionary *> *arr = [NSMutableArray arrayWithCapacity:cats.count];
    for (NSUInteger i = 0; i < cats.count; i++) {
        K93OPDSCatalog *c = cats[i];
        [arr addObject:@{
            @"index": @(i),
            @"name": c.name ?: @"",
            @"url": c.urlString ?: @"",
            @"username": c.username ?: @"",
            @"hasPassword": @(c.password.length > 0),
            @"requiresAuth": @(c.requiresAuth)
        }];
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"catalogs": arr});
}

- (void)handleAddOPDSFD:(int)fd
                headers:(NSDictionary<NSString *, NSString *> *)headers
            initialBody:(const uint8_t *)initialBody
         initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;
    NSString *name = [body[@"name"] isKindOfClass:[NSString class]] ? body[@"name"] : @"";
    NSString *url = [body[@"url"] isKindOfClass:[NSString class]] ? body[@"url"] : @"";
    NSString *user = [body[@"username"] isKindOfClass:[NSString class]] ? body[@"username"] : nil;
    NSString *pass = [body[@"password"] isKindOfClass:[NSString class]] ? body[@"password"] : nil;

    if (name.length == 0 || url.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"name and url are required");
        return;
    }
    [[K93OPDSClient sharedClient] addCatalogWithName:name urlString:url username:user password:pass];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES});
}

- (void)handleEditOPDSFD:(int)fd
                indexStr:(NSString *)indexStr
                 headers:(NSDictionary<NSString *, NSString *> *)headers
             initialBody:(const uint8_t *)initialBody
          initialBodyLen:(size_t)initialBodyLen {
    NSInteger idx = [indexStr integerValue];
    if (idx < 0 || indexStr.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"invalid catalog index");
        return;
    }
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSArray<K93OPDSCatalog *> *cats = [[K93OPDSClient sharedClient] savedCatalogs];
    if ((NSUInteger)idx >= cats.count) {
        k93_send_error(fd, 404, "Not Found", @"catalog index out of range");
        return;
    }
    K93OPDSCatalog *existing = cats[(NSUInteger)idx];
    NSString *name = [body[@"name"] isKindOfClass:[NSString class]] && [body[@"name"] length] > 0 ? body[@"name"] : existing.name;
    NSString *url = [body[@"url"] isKindOfClass:[NSString class]] && [body[@"url"] length] > 0 ? body[@"url"] : existing.urlString;
    NSString *user = [body[@"username"] isKindOfClass:[NSString class]] ? body[@"username"] : existing.username;
    NSString *passInput = [body[@"password"] isKindOfClass:[NSString class]] ? body[@"password"] : @"";
    NSString *finalPass = (passInput.length > 0) ? passInput : existing.password;
    if (user.length == 0) finalPass = @"";

    BOOL ok = [[K93OPDSClient sharedClient] updateCatalogAtIndex:(NSUInteger)idx
                                                            name:name
                                                       urlString:url
                                                        username:user
                                                        password:finalPass];
    if (!ok) {
        k93_send_error(fd, 400, "Bad Request", @"failed to update catalog");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES});
}

- (void)handleDeleteOPDSFD:(int)fd indexStr:(NSString *)indexStr {
    NSInteger idx = [indexStr integerValue];
    NSArray<K93OPDSCatalog *> *cats = [[K93OPDSClient sharedClient] savedCatalogs];
    if (idx < 0 || indexStr.length == 0 || (NSUInteger)idx >= cats.count) {
        k93_send_error(fd, 404, "Not Found", @"catalog index out of range");
        return;
    }
    [[K93OPDSClient sharedClient] removeCatalogAtIndex:(NSUInteger)idx];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES});
}

- (void)handleGetKoSyncFD:(int)fd {
    K93KoSyncClient *ks = [K93KoSyncClient sharedClient];
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"serverURL": ks.serverURL ?: @"",
        @"username": ks.username ?: @"",
        @"configured": @(ks.isConfigured),
        @"deviceId": ks.deviceId ?: @"",
        @"lastSyncStatus": ks.lastSyncStatusMessage ?: @"",
        @"lastSyncDate": @(ks.lastSyncDate ? [ks.lastSyncDate timeIntervalSince1970] : 0)
    });
}

- (void)handleUpdateKoSyncFD:(int)fd
                     headers:(NSDictionary<NSString *, NSString *> *)headers
                 initialBody:(const uint8_t *)initialBody
              initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    K93KoSyncClient *ks = [K93KoSyncClient sharedClient];
    if ([body[@"clear"] boolValue]) {
        [ks clearCredentials];
        k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"configured": @NO});
        return;
    }

    NSString *url = [body[@"serverURL"] isKindOfClass:[NSString class]] ? body[@"serverURL"] : ks.serverURL;
    NSString *user = [body[@"username"] isKindOfClass:[NSString class]] ? body[@"username"] : ks.username;
    NSString *pass = [body[@"password"] isKindOfClass:[NSString class]] ? body[@"password"] : nil;
    [ks configureServerURL:url ?: @"" username:user ?: @"" plainPassword:pass];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"configured": @(ks.isConfigured)});
}

#pragma mark - Modules, Settings & Cache Maintenance Endpoints

- (void)handleGetModulesFD:(int)fd {
    NSArray *mods = [[K93ModuleRegistry sharedRegistry] serializedModules] ?: @[];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"modules": mods});
}

- (void)handleUpdateModuleFD:(int)fd
                    moduleId:(nullable NSString *)pathModuleId
                     headers:(NSDictionary<NSString *, NSString *> *)headers
                 initialBody:(const uint8_t *)initialBody
              initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *modId = pathModuleId.length > 0
        ? [pathModuleId stringByRemovingPercentEncoding]
        : ([body[@"id"] isKindOfClass:[NSString class]] ? body[@"id"] : nil);
    if (modId.length == 0 || ![body[@"enabled"] isKindOfClass:[NSNumber class]]) {
        k93_send_error(fd, 400, "Bad Request", @"id and enabled boolean required");
        return;
    }

    BOOL enabled = [body[@"enabled"] boolValue];
    BOOL stoppingSelf = ([modId isEqualToString:K93ModuleIdControlCenter] && !enabled);

    if (stoppingSelf) {
        /* Send HTTP 200 before disabling control_center (which stops our listening socket). */
        k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"id": modId, @"enabled": @NO});
        dispatch_async(dispatch_get_main_queue(), ^{
            [[K93ModuleRegistry sharedRegistry] setModule:modId enabled:NO];
        });
        return;
    }

    BOOL ok = [[K93ModuleRegistry sharedRegistry] setModule:modId enabled:enabled];
    if (!ok) {
        k93_send_error(fd, 404, "Not Found", @"unknown module id");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"id": modId, @"enabled": @(enabled)});
}

- (void)handleGetSettingsFD:(int)fd {
    NSMutableDictionary *d = [[self currentPreferencesDictionary] mutableCopy];
    d[@"ok"] = @YES;
    d[@"availableFonts"] = [K93FontManager availableFontFamilies] ?: @[@"Literata", @"Atkinson Hyperlegible Next", @"Georgia", @"Palatino", @"Verdana"];
    k93_send_json_obj(fd, 200, "OK", d);
}

- (void)handleUpdateSettingsFD:(int)fd
                       headers:(NSDictionary<NSString *, NSString *> *)headers
                   initialBody:(const uint8_t *)initialBody
                initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;
    [self applyPreferencesDictionary:body preserveControlCenter:YES];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES});
}

- (void)handleClearCachesFD:(int)fd {
    [[K93LibraryManager sharedManager] clearAllCaches];
    [[K93BookCoverGenerator sharedGenerator] clearCache];
    K93CacheStats *stats = [[K93LibraryManager sharedManager] cacheStats];
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"coverCacheCount": @(stats ? stats.coverDiskFileCount : 0),
        @"coverCacheBytes": @(stats ? stats.coverDiskBytes : 0),
        @"chapterCacheCount": @(stats ? stats.chapterCacheEntryCount : 0)
    });
}

#pragma mark - Book Resolution & Browser Reader Endpoints (v1.0.0)

static NSString *k93_reader_kind_for_format(K93BookFormat format) {
    switch (format) {
        case K93BookFormatPDF:  return @"pdf";
        case K93BookFormatDjVu: return @"djvu";
        case K93BookFormatCBZ:  return @"cbz";
        case K93BookFormatM4B:
        case K93BookFormatMP3:  return @"audio";
        default:                return @"reflowable";
    }
}

static NSString *k93_block_type_string(K93TextBlockType type) {
    switch (type) {
        case K93TextBlockHeading1:       return @"h1";
        case K93TextBlockHeading2:       return @"h2";
        case K93TextBlockHeading3:       return @"h3";
        case K93TextBlockHeading4:       return @"h4";
        case K93TextBlockHeading5:       return @"h5";
        case K93TextBlockHeading6:       return @"h6";
        case K93TextBlockBlockquote:     return @"blockquote";
        case K93TextBlockListItem:       return @"li";
        case K93TextBlockCodeBlock:      return @"code";
        case K93TextBlockHorizontalRule: return @"hr";
        case K93TextBlockImage:          return @"img";
        case K93TextBlockParagraph:
        default:                         return @"p";
    }
}

static void k93_flatten_toc_items(NSArray<K93TOCItem *> *items, NSMutableArray<NSDictionary *> *out) {
    for (K93TOCItem *item in items) {
        [out addObject:@{
            @"index": @(out.count),
            @"title": item.title.length > 0 ? item.title : [NSString stringWithFormat:@"Section %lu", (unsigned long)(out.count + 1)],
            @"chapterIndex": @(item.chapterIndex),
            @"pageIndex": @(item.pageIndex),
            @"level": @(item.level)
        }];
        if (item.children.count > 0) {
            k93_flatten_toc_items(item.children, out);
        }
    }
}

static NSDictionary *k93_drawing_to_web_json(K93PageDrawing *d) {
    char hexBuf[10] = "#1E1D1B";
    k93_ink_argb_to_hex(d.colorARGB, hexBuf);
    NSMutableArray<NSArray<NSNumber *> *> *ptsOut = [NSMutableArray array];
    if (d.pointsBlob.length >= K93_INK_BLOB_HEADER_SIZE) {
        size_t ptCount = 0;
        if (k93_ink_blob_point_count(d.pointsBlob.bytes, d.pointsBlob.length, &ptCount) == 0 &&
            ptCount > 0 && ptCount <= K93_INK_MAX_POINTS) {
            K93InkPoint *pts = (K93InkPoint *)malloc(ptCount * sizeof(K93InkPoint));
            if (pts) {
                size_t decoded = k93_ink_decode_blob(d.pointsBlob.bytes, d.pointsBlob.length, pts, ptCount);
                for (size_t i = 0; i < decoded; i++) {
                    [ptsOut addObject:@[@(pts[i].x), @(pts[i].y)]];
                }
                free(pts);
            }
        }
    }
    return @{
        @"id": @(d.drawingId),
        @"bookId": @(d.bookId),
        @"pageIndex": @(d.pageIndex),
        @"tool": @((NSInteger)d.tool),
        @"colorARGB": @(d.colorARGB),
        @"colorHex": [NSString stringWithUTF8String:hexBuf] ?: @"#1E1D1B",
        @"widthNorm": @(d.widthNorm),
        @"bbox": @{
            @"minX": @(d.bboxMinX),
            @"minY": @(d.bboxMinY),
            @"maxX": @(d.bboxMaxX),
            @"maxY": @(d.bboxMaxY)
        },
        @"points": ptsOut,
        @"pointsBlobBase64": d.pointsBlob ? [d.pointsBlob base64EncodedStringWithOptions:0] : @"",
        @"createdAt": @(d.createdAt),
        @"updatedAt": @(d.updatedAt)
    };
}

- (BOOL)isFilePathStrictlyInsideLibraryRoot:(NSString *)filePath {
    if (filePath.length == 0 || self.rootDirectory.length == 0) return NO;
    NSString *stdRoot = [[self.rootDirectory stringByStandardizingPath] stringByResolvingSymlinksInPath];
    NSString *stdPath = [[filePath stringByStandardizingPath] stringByResolvingSymlinksInPath];
    NSString *prefix = [stdRoot hasSuffix:@"/"] ? stdRoot : [stdRoot stringByAppendingString:@"/"];
    return [stdPath hasPrefix:prefix];
}

- (nullable K93Book *)resolveBookForIdentifier:(NSString *)bookIdentifier {
    if (bookIdentifier.length == 0) return nil;
    K93Database *db = [self activeDatabase];
    K93Book *book = nil;

    if (k93_is_ascii_digits(bookIdentifier, 18)) {
        int64_t bid = [bookIdentifier longLongValue];
        if (bid > 0) {
            book = [db bookForId:bid];
        }
    }
    if (!book) {
        NSString *safeRel = k93_validate_book_url_name(bookIdentifier);
        if (safeRel.length > 0) {
            NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeRel];
            book = [db bookForPath:fullPath];
            if (!book && [[NSFileManager defaultManager] fileExistsAtPath:fullPath]) {
                K93Book *tmp = [[K93Book alloc] init];
                tmp.filePath = fullPath;
                tmp.fileName = safeRel.lastPathComponent;
                tmp.title = [safeRel.lastPathComponent stringByDeletingPathExtension];
                tmp.author = @"";
                tmp.format = K93BookFormatFromPath(safeRel);
                book = [db upsertBook:tmp] ?: tmp;
            }
        }
    }
    if (!book || book.filePath.length == 0) return nil;
    if (![self isFilePathStrictlyInsideLibraryRoot:book.filePath]) return nil;
    if (![[NSFileManager defaultManager] fileExistsAtPath:book.filePath]) return nil;
    return book;
}

- (NSArray<NSDictionary *> *)serializedBookmarksForBookId:(int64_t)bookId {
    if (bookId <= 0) return @[];
    NSArray<K93Bookmark *> *bms = [[self activeDatabase] bookmarksForBookId:bookId] ?: @[];
    NSMutableArray<NSDictionary *> *out = [NSMutableArray arrayWithCapacity:bms.count];
    for (K93Bookmark *b in bms) {
        [out addObject:@{
            @"id": @(b.bookmarkId),
            @"bookId": @(b.bookId),
            @"pageIndex": @(b.pageIndex),
            @"chapterIndex": @(b.chapterIndex),
            @"charOffset": @(b.charOffset),
            @"timestampSec": @(b.timestampSeconds),
            @"label": b.label ?: @"",
            @"excerpt": b.excerpt ?: @"",
            @"createdAt": @(b.createdAt)
        }];
    }
    return out;
}

- (NSArray<NSDictionary *> *)serializedAnnotationsForBook:(K93Book *)book {
    if (!book || book.bookId <= 0) return @[];
    K93Database *db = [self activeDatabase];
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (K93Highlight *h in ([db highlightsForBookId:book.bookId] ?: @[])) {
        [out addObject:@{
            @"kind": @"highlight",
            @"id": @(h.highlightId),
            @"bookId": @(h.bookId),
            @"chapterIndex": @(h.chapterIndex),
            @"pageIndex": @(h.pageIndex),
            @"charOffset": @(h.charOffset),
            @"charLength": @(h.charLength),
            @"selectedText": h.selectedText ?: @"",
            @"note": h.note ?: @"",
            @"colorHex": h.colorHex ?: @"#FFE58F",
            @"createdAt": @(h.createdAt)
        }];
    }
    for (K93AudioNote *an in ([db audioNotesForBookId:book.bookId] ?: @[])) {
        [out addObject:@{
            @"kind": @"audio_note",
            @"id": @(an.noteId),
            @"bookId": @(an.bookId),
            @"chapterIndex": @(an.chapterIndex),
            @"pageIndex": @(0),
            @"timestampSec": @(an.timestampSeconds),
            @"chapterTitle": an.chapterTitle ?: @"",
            @"selectedText": @"",
            @"note": an.note ?: @"",
            @"colorHex": @"#2E5A78",
            @"createdAt": @(an.createdAt)
        }];
    }
    return out;
}

- (void)handleGetReaderMetaFD:(int)fd bookIdentifier:(NSString *)bookIdentifier {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }

    NSString *kind = k93_reader_kind_for_format(book.format);
    NSMutableArray<NSDictionary *> *chaptersOut = [NSMutableArray array];
    NSInteger chapterCount = 0;
    NSInteger pageCount = MAX(0, book.totalPages);
    double durationSec = book.durationSeconds;

    @autoreleasepool {
        if ([kind isEqualToString:@"reflowable"]) {
            NSError *err = nil;
            K93TextDocument *doc = [K93CoreTextPaginator loadDocumentAtPath:book.filePath
                                                                     format:book.format
                                                              targetChapter:0
                                                                      error:&err];
            if (!doc) {
                k93_send_error(fd, 422, "Unprocessable Entity",
                               err.localizedDescription ?: @"Unable to parse book");
                return;
            }
            chapterCount = (NSInteger)doc.chapters.count;
            pageCount = chapterCount;

            NSMutableDictionary<NSNumber *, NSString *> *tocTitleByCh = [NSMutableDictionary dictionary];
            NSMutableArray<NSDictionary *> *flatToc = [NSMutableArray array];
            if (doc.tableOfContents.count > 0) {
                k93_flatten_toc_items(doc.tableOfContents, flatToc);
                for (NSDictionary *ti in flatToc) {
                    NSNumber *ci = ti[@"chapterIndex"];
                    NSString *tt = ti[@"title"];
                    if (ci && [ci integerValue] >= 0 && tt.length > 0 && !tocTitleByCh[ci]) {
                        tocTitleByCh[ci] = tt;
                    }
                }
            }
            for (NSUInteger i = 0; i < doc.chapters.count; i++) {
                K93TextChapter *ch = doc.chapters[i];
                NSString *t = tocTitleByCh[@((NSInteger)i)] ?: (ch.title.length > 0 ? ch.title : [NSString stringWithFormat:@"Chapter %lu", (unsigned long)(i + 1)]);
                [chaptersOut addObject:@{
                    @"index": @((NSInteger)i),
                    @"title": t,
                    @"href": ch.href ?: @""
                }];
            }
        } else if ([kind isEqualToString:@"pdf"]) {
            K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:book.filePath];
            if (!pdf) {
                k93_send_error(fd, 422, "Unprocessable Entity", @"Unable to open PDF document");
                return;
            }
            pageCount = pdf.pageCount;
            chapterCount = pageCount;
            if (pdf.tableOfContents.count > 0) {
                k93_flatten_toc_items(pdf.tableOfContents, chaptersOut);
            }
            [pdf clearCache];
        } else if ([kind isEqualToString:@"djvu"]) {
            K93DjVuDocument *djvu = [[K93DjVuDocument alloc] initWithFilePath:book.filePath];
            if (!djvu) {
                k93_send_error(fd, 422, "Unprocessable Entity", @"Unable to open DjVu document");
                return;
            }
            pageCount = djvu.pageCount;
            chapterCount = pageCount;
            if (djvu.tableOfContents.count > 0) {
                k93_flatten_toc_items(djvu.tableOfContents, chaptersOut);
            }
            [djvu clearCache];
        } else if ([kind isEqualToString:@"cbz"]) {
            K93CBZDocument *cbz = [[K93CBZDocument alloc] initWithFilePath:book.filePath];
            if (!cbz) {
                k93_send_error(fd, 422, "Unprocessable Entity", @"Unable to open CBZ archive");
                return;
            }
            pageCount = cbz.pageCount;
            chapterCount = pageCount;
            [cbz clearCache];
        } else if ([kind isEqualToString:@"audio"]) {
            K93AudiobookDocument *aud = [[K93AudiobookDocument alloc] initWithFilePath:book.filePath loadArtwork:NO];
            if (aud) {
                if (aud.durationSeconds > 0.0) durationSec = aud.durationSeconds;
                for (K93AudioChapter *ac in (aud.chapters ?: @[])) {
                    [chaptersOut addObject:@{
                        @"index": @(ac.index),
                        @"title": ac.title.length > 0 ? ac.title : [NSString stringWithFormat:@"Chapter %ld", (long)(ac.index + 1)],
                        @"startSec": @(ac.startSeconds),
                        @"durationSec": @(ac.durationSeconds)
                    }];
                }
                chapterCount = (NSInteger)chaptersOut.count;
            }
        }
    }

    NSMutableArray<NSDictionary *> *customFontsOut = [NSMutableArray array];
    for (K93CustomFontRecord *r in ([K93FontManager installedCustomFontRecords] ?: @[])) {
        NSString *fn = r.filePath.lastPathComponent ?: @"";
        NSString *safeFn = [K93WiFiServer sanitizeFontFilename:fn];
        if (!safeFn) continue;
        NSString *enc = [safeFn stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]] ?: safeFn;
        [customFontsOut addObject:@{
            @"familyName": r.familyName ?: @"",
            @"styleName": r.styleName ?: @"Regular",
            @"fileName": safeFn,
            @"url": [NSString stringWithFormat:@"/api/fonts/%@", enc]
        }];
    }

    NSMutableArray<NSDictionary *> *bundledFontsOut = [NSMutableArray array];
    for (NSString *bfn in ([K93FontManager bundledFontFilenames] ?: @[])) {
        NSString *safeFn = [K93WiFiServer sanitizeFontFilename:bfn];
        if (!safeFn) continue;
        NSString *fam = [safeFn hasPrefix:@"Literata"] ? @"Literata" :
                        ([safeFn hasPrefix:@"Atkinson"] ? @"Atkinson Hyperlegible Next" : [safeFn stringByDeletingPathExtension]);
        NSString *lower = safeFn.lowercaseString;
        NSString *style = ([lower rangeOfString:@"bolditalic"].location != NSNotFound) ? @"Bold Italic" :
                          (([lower rangeOfString:@"bold"].location != NSNotFound) ? @"Bold" :
                          (([lower rangeOfString:@"italic"].location != NSNotFound) ? @"Italic" : @"Regular"));
        NSString *enc = [safeFn stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]] ?: safeFn;
        [bundledFontsOut addObject:@{
            @"familyName": fam,
            @"styleName": style,
            @"fileName": safeFn,
            @"url": [NSString stringWithFormat:@"/api/fonts/%@", enc]
        }];
    }

    NSString *bookIdentStr = (book.bookId > 0) ? [NSString stringWithFormat:@"%lld", book.bookId] : bookIdentifier;
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"bookId": @(book.bookId),
        @"title": book.title.length > 0 ? book.title : (book.fileName ?: @"Book"),
        @"author": book.author ?: @"",
        @"format": K93BookFormatBadgeTitle(book.format),
        @"readerKind": kind,
        @"chapterCount": @(chapterCount),
        @"pageCount": @(pageCount),
        @"chapters": chaptersOut,
        @"progress": @(book.progress),
        @"currentPage": @(book.currentPage),
        @"currentChapter": @(book.currentChapter),
        @"charOffset": @(book.charOffset),
        @"durationSec": @(durationSec),
        @"lastPositionSec": @(book.lastPositionSeconds),
        @"fileUrl": [NSString stringWithFormat:@"/api/books/%@/file", bookIdentStr],
        @"bookmarks": [self serializedBookmarksForBookId:book.bookId],
        @"annotations": [self serializedAnnotationsForBook:book],
        @"customFonts": customFontsOut,
        @"bundledFonts": bundledFontsOut
    });
}

- (void)handleGetReaderChapterFD:(int)fd
                  bookIdentifier:(NSString *)bookIdentifier
                 chapterIndexStr:(NSString *)chapterIndexStr {
    if (!k93_is_bounded_digits(chapterIndexStr, 7)) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid chapter index");
        return;
    }
    NSInteger chIdx = [chapterIndexStr integerValue];
    if (chIdx < 0) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid chapter index");
        return;
    }

    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    if (![k93_reader_kind_for_format(book.format) isEqualToString:@"reflowable"]) {
        k93_send_error(fd, 400, "Bad Request", @"Chapter streaming is only supported for reflowable book formats");
        return;
    }

    @autoreleasepool {
        NSError *err = nil;
        K93TextDocument *doc = [K93CoreTextPaginator loadDocumentAtPath:book.filePath
                                                                 format:book.format
                                                          targetChapter:chIdx
                                                                  error:&err];
        if (!doc) {
            k93_send_error(fd, 422, "Unprocessable Entity", err.localizedDescription ?: @"Unable to parse chapter");
            return;
        }
        if (chIdx >= (NSInteger)doc.chapters.count) {
            k93_send_error(fd, 404, "Not Found", @"Chapter index out of range");
            return;
        }
        K93TextChapter *ch = [doc ensureChapterLoaded:chIdx];
        if (!ch) ch = doc.chapters[(NSUInteger)chIdx];

        NSMutableArray<NSDictionary *> *blocksOut = [NSMutableArray arrayWithCapacity:ch.blocks.count];
        for (K93TextBlock *blk in (ch.blocks ?: @[])) {
            NSMutableArray<NSDictionary *> *spansOut = [NSMutableArray arrayWithCapacity:blk.spans.count];
            for (K93InlineSpan *sp in (blk.spans ?: @[])) {
                if (sp.style == K93InlineStyleNone || sp.range.length == 0) continue;
                [spansOut addObject:@{
                    @"start": @(sp.range.location),
                    @"len": @(sp.range.length),
                    @"b": @((sp.style & K93InlineStyleBold) != 0 ? 1 : 0),
                    @"i": @((sp.style & K93InlineStyleItalic) != 0 ? 1 : 0),
                    @"c": @((sp.style & K93InlineStyleCode) != 0 ? 1 : 0),
                    @"u": @((sp.style & K93InlineStyleUnderline) != 0 ? 1 : 0)
                }];
            }
            NSMutableDictionary *bd = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                                       k93_block_type_string(blk.type), @"type",
                                       blk.text ?: @"", @"text",
                                       nil];
            if (spansOut.count > 0) bd[@"spans"] = spansOut;
            if (blk.listOrdinal > 0) bd[@"ordinal"] = @(blk.listOrdinal);
            if (blk.type == K93TextBlockImage) {
                bd[@"alt"] = blk.imageAlt ?: @"";
                bd[@"href"] = blk.imageHref ?: @"";
            }
            [blocksOut addObject:bd];
        }

        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"bookId": @(book.bookId),
            @"chapterIndex": @(chIdx),
            @"chapterCount": @(doc.chapters.count),
            @"title": ch.title.length > 0 ? ch.title : [NSString stringWithFormat:@"Chapter %ld", (long)(chIdx + 1)],
            @"blocks": blocksOut
        });
    }
}

- (void)handleServeBookFileFD:(int)fd
               bookIdentifier:(NSString *)bookIdentifier
                      headers:(NSDictionary<NSString *, NSString *> *)headers
                       isHead:(BOOL)isHead {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    const char *mime = k93_mime_type_for_book(book.format, book.fileName);
    NSString *fname = book.fileName.length > 0 ? book.fileName : book.filePath.lastPathComponent;
    if (!k93_stream_file_range_fd(fd, book.filePath, mime, fname, headers[@"range"], isHead, NO)) {
        k93_send_error(fd, 404, "Not Found", @"Book file not found");
    }
}

- (void)handleGetBookCoverFD:(int)fd bookIdentifier:(NSString *)bookIdentifier {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *coversDir = [self.rootDirectory stringByAppendingPathComponent:@".covers"];
        NSString *candidate = nil;
        if (book.coverCachePath.length > 0 &&
            [self isFilePathStrictlyInsideLibraryRoot:book.coverCachePath] &&
            [fm fileExistsAtPath:book.coverCachePath]) {
            candidate = book.coverCachePath;
        } else if (book.partialMD5.length == 32) {
            NSString *p = [coversDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jpg", book.partialMD5]];
            if ([fm fileExistsAtPath:p]) candidate = p;
        }
        if (!candidate && book.bookId > 0) {
            NSString *p = [coversDir stringByAppendingPathComponent:[NSString stringWithFormat:@"book_%lld.jpg", book.bookId]];
            if ([fm fileExistsAtPath:p]) candidate = p;
        }
        if (candidate) {
            NSData *jpg = [NSData dataWithContentsOfFile:candidate];
            if (jpg.length > 0) {
                k93_send_response(fd, 200, "OK", "image/jpeg", jpg.bytes, jpg.length);
                return;
            }
        }
        UIImage *img = [[K93LibraryManager sharedManager] coverImageForBook:book targetSize:CGSizeMake(240.0, 360.0)];
        NSData *jpg = img ? UIImageJPEGRepresentation(img, 0.80) : nil;
        if (jpg.length > 0) {
            k93_send_response(fd, 200, "OK", "image/jpeg", jpg.bytes, jpg.length);
            return;
        }
    }
    k93_send_error(fd, 404, "Not Found", @"Cover not available");
}

- (void)handleGetCBZPageFD:(int)fd
            bookIdentifier:(NSString *)bookIdentifier
              pageIndexStr:(NSString *)pageIndexStr {
    if (!k93_is_bounded_digits(pageIndexStr, 7)) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid page index");
        return;
    }
    NSInteger pgIdx = [pageIndexStr integerValue];
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.format != K93BookFormatCBZ) {
        k93_send_error(fd, 404, "Not Found", @"CBZ comic not found");
        return;
    }
    @autoreleasepool {
        K93CBZDocument *cbz = [[K93CBZDocument alloc] initWithFilePath:book.filePath];
        if (!cbz || pgIdx < 0 || pgIdx >= cbz.pageCount) {
            k93_send_error(fd, 404, "Not Found", @"Comic page out of range");
            return;
        }
        NSData *rawImg = [cbz rawImageDataForPage:pgIdx];
        [cbz clearCache];
        if (rawImg.length == 0) {
            k93_send_error(fd, 404, "Not Found", @"Unable to extract comic page");
            return;
        }
        const char *mime = k93_detect_image_mime(rawImg.bytes, rawImg.length);
        k93_send_response(fd, 200, "OK", mime, rawImg.bytes, rawImg.length);
    }
}

- (void)handleGetDjVuPageFD:(int)fd
             bookIdentifier:(NSString *)bookIdentifier
               pageIndexStr:(NSString *)pageIndexStr {
    if (!k93_is_bounded_digits(pageIndexStr, 7)) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid page index");
        return;
    }
    NSInteger pgIdx = [pageIndexStr integerValue];
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.format != K93BookFormatDjVu) {
        k93_send_error(fd, 404, "Not Found", @"DjVu book not found");
        return;
    }
    @autoreleasepool {
        K93DjVuDocument *djvu = [[K93DjVuDocument alloc] initWithFilePath:book.filePath];
        if (!djvu || pgIdx < 0 || pgIdx >= djvu.pageCount) {
            k93_send_error(fd, 404, "Not Found", @"DjVu page out of range");
            return;
        }
        UIImage *img = [djvu renderPage:pgIdx
                             targetSize:CGSizeMake(1000.0, 1400.0)
                                  scale:1.0
                               cropMode:K93PDFCropModeNone
                                  theme:K93ThemeModeDay];
        [djvu clearCache];
        NSData *jpg = img ? UIImageJPEGRepresentation(img, 0.84) : nil;
        if (jpg.length == 0) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to render DjVu page");
            return;
        }
        k93_send_response(fd, 200, "OK", "image/jpeg", jpg.bytes, jpg.length);
    }
}

- (void)handleGetFontFileFD:(int)fd encodedName:(NSString *)encodedName isHead:(BOOL)isHead {
    NSString *safeName = [K93WiFiServer sanitizeFontFilename:encodedName];
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid or unsafe font filename");
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *resolvedPath = nil;

    NSString *customDir = [K93FontManager customFontsDirectory];
    if (customDir.length > 0) {
        NSString *stdDir = [[customDir stringByStandardizingPath] stringByResolvingSymlinksInPath];
        NSString *prefix = [stdDir hasSuffix:@"/"] ? stdDir : [stdDir stringByAppendingString:@"/"];
        NSString *cand = [[[stdDir stringByAppendingPathComponent:safeName] stringByStandardizingPath] stringByResolvingSymlinksInPath];
        if ([cand hasPrefix:prefix] && [fm fileExistsAtPath:cand]) {
            resolvedPath = cand;
        }
    }
    if (!resolvedPath) {
        NSString *bundleFonts = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"fonts"];
        if (bundleFonts.length > 0) {
            NSString *stdDir = [[bundleFonts stringByStandardizingPath] stringByResolvingSymlinksInPath];
            NSString *prefix = [stdDir hasSuffix:@"/"] ? stdDir : [stdDir stringByAppendingString:@"/"];
            NSString *cand = [[[stdDir stringByAppendingPathComponent:safeName] stringByStandardizingPath] stringByResolvingSymlinksInPath];
            if ([cand hasPrefix:prefix] && [fm fileExistsAtPath:cand]) {
                resolvedPath = cand;
            }
        }
    }
    if (!resolvedPath) {
        k93_send_error(fd, 404, "Not Found", @"Font file not found");
        return;
    }
    const char *mime = [safeName.lowercaseString hasSuffix:@".otf"] ? "font/otf" : "font/ttf";
    if (!k93_stream_file_range_fd(fd, resolvedPath, mime, safeName, nil, isHead, YES)) {
        k93_send_error(fd, 404, "Not Found", @"Font file unreadable");
    }
}

- (void)handleUpdateBookProgressFD:(int)fd
                    bookIdentifier:(NSString *)bookIdentifier
                           headers:(NSDictionary<NSString *, NSString *> *)headers
                       initialBody:(const uint8_t *)initialBody
                    initialBodyLen:(size_t)initialBodyLen {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    K93Database *db = [self activeDatabase];
    double progress = [body[@"progress"] isKindOfClass:[NSNumber class]]
        ? fmax(0.0, fmin(1.0, [body[@"progress"] doubleValue]))
        : book.progress;
    NSInteger currentChapter = [body[@"currentChapter"] isKindOfClass:[NSNumber class]]
        ? MAX(0, [body[@"currentChapter"] integerValue])
        : book.currentChapter;

    BOOL ok = NO;
    if (K93BookFormatIsAudiobook(book.format)) {
        double posSec = [body[@"positionSec"] isKindOfClass:[NSNumber class]]
            ? fmax(0.0, [body[@"positionSec"] doubleValue])
            : book.lastPositionSeconds;
        double durSec = [body[@"durationSec"] isKindOfClass:[NSNumber class]]
            ? fmax(0.0, [body[@"durationSec"] doubleValue])
            : book.durationSeconds;
        if (durSec > 0.0 && ![body[@"progress"] isKindOfClass:[NSNumber class]]) {
            progress = fmax(0.0, fmin(1.0, posSec / durSec));
        }
        ok = [db updateAudiobookPosition:posSec
                                duration:durSec
                          currentChapter:currentChapter
                                progress:progress
                               forBookId:book.bookId];
    } else {
        NSInteger currentPage = [body[@"currentPage"] isKindOfClass:[NSNumber class]]
            ? MAX(0, [body[@"currentPage"] integerValue])
            : book.currentPage;
        NSInteger totalPages = [body[@"totalPages"] isKindOfClass:[NSNumber class]]
            ? MAX(0, [body[@"totalPages"] integerValue])
            : book.totalPages;
        NSInteger charOffset = [body[@"charOffset"] isKindOfClass:[NSNumber class]]
            ? MAX(0, [body[@"charOffset"] integerValue])
            : book.charOffset;
        ok = [db updateProgressForBookId:book.bookId
                             currentPage:currentPage
                              totalPages:totalPages
                          currentChapter:currentChapter
                              charOffset:charOffset
                                progress:progress];
    }

    if (!ok) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to update progress");
        return;
    }

    if (progress >= 0.995 && book.readingStatus != K93ReadingStatusFinished) {
        [db updateReadingStatus:K93ReadingStatusFinished forBookId:book.bookId];
    } else if (progress > 0.005 && book.readingStatus == K93ReadingStatusUnread) {
        [db updateReadingStatus:K93ReadingStatusReading forBookId:book.bookId];
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"bookId": @(book.bookId),
        @"progress": @(progress)
    });
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

- (void)handleGetBookBookmarksFD:(int)fd bookIdentifier:(NSString *)bookIdentifier {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"bookId": @(book.bookId),
        @"bookmarks": [self serializedBookmarksForBookId:book.bookId]
    });
}

- (void)handleAddBookBookmarkFD:(int)fd
                 bookIdentifier:(NSString *)bookIdentifier
                        headers:(NSDictionary<NSString *, NSString *> *)headers
                    initialBody:(const uint8_t *)initialBody
                 initialBodyLen:(size_t)initialBodyLen {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    K93Bookmark *bm = [[K93Bookmark alloc] init];
    bm.bookId = book.bookId;
    bm.pageIndex = [body[@"pageIndex"] isKindOfClass:[NSNumber class]] ? MAX(0, [body[@"pageIndex"] integerValue]) : book.currentPage;
    bm.chapterIndex = [body[@"chapterIndex"] isKindOfClass:[NSNumber class]] ? MAX(0, [body[@"chapterIndex"] integerValue]) : book.currentChapter;
    bm.charOffset = [body[@"charOffset"] isKindOfClass:[NSNumber class]] ? MAX(0, [body[@"charOffset"] integerValue]) : 0;
    bm.timestampSeconds = [body[@"timestampSec"] isKindOfClass:[NSNumber class]] ? [body[@"timestampSec"] doubleValue] : -1.0;
    NSString *lbl = [body[@"label"] isKindOfClass:[NSString class]] ? body[@"label"] : @"Bookmark";
    if (lbl.length > 240) lbl = [lbl substringToIndex:240];
    bm.label = lbl.length > 0 ? lbl : @"Bookmark";
    NSString *ex = [body[@"excerpt"] isKindOfClass:[NSString class]] ? body[@"excerpt"] : @"";
    if (ex.length > 500) ex = [ex substringToIndex:500];
    bm.excerpt = ex;
    bm.createdAt = [[NSDate date] timeIntervalSince1970];

    K93Bookmark *saved = [[self activeDatabase] addBookmark:bm];
    if (!saved || saved.bookmarkId <= 0) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to save bookmark");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"bookmark": @{
            @"id": @(saved.bookmarkId),
            @"bookId": @(saved.bookId),
            @"pageIndex": @(saved.pageIndex),
            @"chapterIndex": @(saved.chapterIndex),
            @"charOffset": @(saved.charOffset),
            @"timestampSec": @(saved.timestampSeconds),
            @"label": saved.label ?: @"",
            @"excerpt": saved.excerpt ?: @"",
            @"createdAt": @(saved.createdAt)
        }
    });
}

- (void)handleDeleteBookBookmarkFD:(int)fd
                    bookIdentifier:(NSString *)bookIdentifier
                     bookmarkIdStr:(NSString *)bookmarkIdStr {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    if (!k93_is_bounded_digits(bookmarkIdStr, 18)) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid bookmark id");
        return;
    }
    int64_t bmId = [bookmarkIdStr longLongValue];
    K93Database *db = [self activeDatabase];
    BOOL belongs = NO;
    for (K93Bookmark *b in ([db bookmarksForBookId:book.bookId] ?: @[])) {
        if (b.bookmarkId == bmId) { belongs = YES; break; }
    }
    if (!belongs) {
        k93_send_error(fd, 404, "Not Found", @"Bookmark not found for book");
        return;
    }
    if (![db deleteBookmarkWithId:bmId]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to delete bookmark");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"deleted": @(bmId)});
}

- (void)handleGetBookAnnotationsFD:(int)fd bookIdentifier:(NSString *)bookIdentifier {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"bookId": @(book.bookId),
        @"annotations": [self serializedAnnotationsForBook:book]
    });
}

- (void)handleAddBookAnnotationFD:(int)fd
                   bookIdentifier:(NSString *)bookIdentifier
                          headers:(NSDictionary<NSString *, NSString *> *)headers
                      initialBody:(const uint8_t *)initialBody
                   initialBodyLen:(size_t)initialBodyLen {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    K93Database *db = [self activeDatabase];
    NSString *kindStr = [body[@"kind"] isKindOfClass:[NSString class]] ? body[@"kind"] : @"highlight";
    BOOL isAudioNote = ([kindStr isEqualToString:@"audio_note"] ||
                        (K93BookFormatIsAudiobook(book.format) && [body[@"timestampSec"] isKindOfClass:[NSNumber class]]));

    if (isAudioNote) {
        K93AudioNote *an = [[K93AudioNote alloc] init];
        an.bookId = book.bookId;
        an.timestampSeconds = [body[@"timestampSec"] isKindOfClass:[NSNumber class]] ? fmax(0.0, [body[@"timestampSec"] doubleValue]) : book.lastPositionSeconds;
        an.chapterIndex = [body[@"chapterIndex"] isKindOfClass:[NSNumber class]] ? MAX(0, [body[@"chapterIndex"] integerValue]) : book.currentChapter;
        an.chapterTitle = [body[@"chapterTitle"] isKindOfClass:[NSString class]] ? body[@"chapterTitle"] : @"";
        NSString *note = [body[@"note"] isKindOfClass:[NSString class]] ? body[@"note"] : @"";
        if (note.length > 4000) note = [note substringToIndex:4000];
        an.note = note;
        an.createdAt = [[NSDate date] timeIntervalSince1970];
        K93AudioNote *saved = [db addAudioNote:an];
        if (!saved || saved.noteId <= 0) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to save audio note");
            return;
        }
        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"annotation": @{
                @"kind": @"audio_note",
                @"id": @(saved.noteId),
                @"bookId": @(saved.bookId),
                @"chapterIndex": @(saved.chapterIndex),
                @"pageIndex": @(0),
                @"timestampSec": @(saved.timestampSeconds),
                @"chapterTitle": saved.chapterTitle ?: @"",
                @"selectedText": @"",
                @"note": saved.note ?: @"",
                @"colorHex": @"#2E5A78",
                @"createdAt": @(saved.createdAt)
            }
        });
        return;
    }

    K93Highlight *hl = [[K93Highlight alloc] init];
    hl.bookId = book.bookId;
    hl.chapterIndex = [body[@"chapterIndex"] isKindOfClass:[NSNumber class]] ? MAX(0, [body[@"chapterIndex"] integerValue]) : book.currentChapter;
    hl.pageIndex = [body[@"pageIndex"] isKindOfClass:[NSNumber class]] ? MAX(0, [body[@"pageIndex"] integerValue]) : book.currentPage;
    hl.charOffset = [body[@"charOffset"] isKindOfClass:[NSNumber class]] ? MAX(0, [body[@"charOffset"] integerValue]) : 0;
    NSString *sel = [body[@"selectedText"] isKindOfClass:[NSString class]] ? body[@"selectedText"] : @"";
    if (sel.length > 4000) sel = [sel substringToIndex:4000];
    hl.selectedText = sel;
    hl.charLength = [body[@"charLength"] isKindOfClass:[NSNumber class]] ? MAX(0, [body[@"charLength"] integerValue]) : (NSInteger)sel.length;
    NSString *note = [body[@"note"] isKindOfClass:[NSString class]] ? body[@"note"] : @"";
    if (note.length > 4000) note = [note substringToIndex:4000];
    hl.note = note;
    if (hl.selectedText.length == 0 && hl.note.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"selectedText or note required");
        return;
    }
    NSString *col = [body[@"colorHex"] isKindOfClass:[NSString class]] ? body[@"colorHex"] : @"#FFE58F";
    uint32_t dummyARGB = 0;
    hl.colorHex = (col.length == 7 && [col hasPrefix:@"#"] && k93_ink_hex_to_argb(col.UTF8String, &dummyARGB)) ? col : @"#FFE58F";
    hl.createdAt = [[NSDate date] timeIntervalSince1970];

    K93Highlight *saved = [db addHighlight:hl];
    if (!saved || saved.highlightId <= 0) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to save annotation");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"annotation": @{
            @"kind": @"highlight",
            @"id": @(saved.highlightId),
            @"bookId": @(saved.bookId),
            @"chapterIndex": @(saved.chapterIndex),
            @"pageIndex": @(saved.pageIndex),
            @"charOffset": @(saved.charOffset),
            @"charLength": @(saved.charLength),
            @"selectedText": saved.selectedText ?: @"",
            @"note": saved.note ?: @"",
            @"colorHex": saved.colorHex ?: @"#FFE58F",
            @"createdAt": @(saved.createdAt)
        }
    });
}

- (void)handleDeleteBookAnnotationFD:(int)fd
                      bookIdentifier:(NSString *)bookIdentifier
                     annotationIdStr:(NSString *)annotationIdStr
                         queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    if (!k93_is_bounded_digits(annotationIdStr, 18)) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid annotation id");
        return;
    }
    int64_t annId = [annotationIdStr longLongValue];
    K93Database *db = [self activeDatabase];

    if ([queryParams[@"kind"] isEqualToString:@"audio_note"]) {
        BOOL belongs = NO;
        for (K93AudioNote *an in ([db audioNotesForBookId:book.bookId] ?: @[])) {
            if (an.noteId == annId) { belongs = YES; break; }
        }
        if (!belongs) {
            k93_send_error(fd, 404, "Not Found", @"Audio note not found for book");
            return;
        }
        if (![db deleteAudioNoteWithId:annId]) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to delete audio note");
            return;
        }
        k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"deleted": @(annId), @"kind": @"audio_note"});
        return;
    }

    BOOL belongs = NO;
    for (K93Highlight *h in ([db highlightsForBookId:book.bookId] ?: @[])) {
        if (h.highlightId == annId) { belongs = YES; break; }
    }
    if (!belongs) {
        k93_send_error(fd, 404, "Not Found", @"Annotation not found for book");
        return;
    }
    if (![db deleteHighlightWithId:annId]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to delete annotation");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"deleted": @(annId), @"kind": @"highlight"});
}

#pragma mark - Vector Ink Drawings API (/api/books/{id}/drawings)

- (void)handleGetBookDrawingsFD:(int)fd
                 bookIdentifier:(NSString *)bookIdentifier
                    queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    K93Database *db = [self activeDatabase];
    NSString *pageStr = queryParams[@"page"];
    NSArray<K93PageDrawing *> *drawings = nil;
    if (pageStr.length > 0) {
        if (!k93_is_bounded_digits(pageStr, 7)) {
            k93_send_error(fd, 400, "Bad Request", @"Invalid page query parameter");
            return;
        }
        drawings = [db drawingsForBookId:book.bookId pageIndex:[pageStr integerValue]] ?: @[];
    } else {
        drawings = [db allDrawingsForBookId:book.bookId] ?: @[];
    }
    NSMutableArray<NSDictionary *> *out = [NSMutableArray arrayWithCapacity:drawings.count];
    for (K93PageDrawing *d in drawings) {
        [out addObject:k93_drawing_to_web_json(d)];
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"bookId": @(book.bookId),
        @"count": @(out.count),
        @"drawings": out
    });
}

- (void)handleAddBookDrawingFD:(int)fd
                bookIdentifier:(NSString *)bookIdentifier
                       headers:(NSDictionary<NSString *, NSString *> *)headers
                   initialBody:(const uint8_t *)initialBody
                initialBodyLen:(size_t)initialBodyLen {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSInteger pageIndex = 0;
    id rawPage = body[@"pageIndex"] ?: body[@"page_index"];
    if ([rawPage isKindOfClass:[NSNumber class]]) {
        pageIndex = [rawPage integerValue];
    }
    if (pageIndex < 0) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid pageIndex");
        return;
    }

    K93InkToolType tool = K93InkToolPen;
    id rawTool = body[@"tool"];
    if ([rawTool isKindOfClass:[NSNumber class]]) {
        NSInteger tv = [(NSNumber *)rawTool integerValue];
        tool = (tv == K93InkToolHighlighter) ? K93InkToolHighlighter : K93InkToolPen;
    } else if ([rawTool isKindOfClass:[NSString class]]) {
        if ([[(NSString *)rawTool lowercaseString] isEqualToString:@"highlighter"]) {
            tool = K93InkToolHighlighter;
        }
    }

    uint32_t colorARGB = 0xFF1E1D1Bu;
    id rawColARGB = body[@"colorARGB"] ?: body[@"color_argb"];
    id rawColHex = body[@"colorHex"] ?: body[@"color_hex"] ?: body[@"color"];
    if ([rawColARGB isKindOfClass:[NSNumber class]]) {
        colorARGB = [(NSNumber *)rawColARGB unsignedIntValue];
        if ((colorARGB & 0xFF000000u) == 0) colorARGB |= 0xFF000000u;
    } else if ([rawColHex isKindOfClass:[NSString class]]) {
        uint32_t parsed = 0;
        if (k93_ink_hex_to_argb([(NSString *)rawColHex UTF8String], &parsed)) {
            colorARGB = parsed;
        }
    }

    CGFloat widthNorm = 0.004;
    id rawWidth = body[@"widthNorm"] ?: body[@"width_norm"];
    if ([rawWidth isKindOfClass:[NSNumber class]]) {
        widthNorm = (CGFloat)fmax(0.0005, fmin(0.08, [(NSNumber *)rawWidth doubleValue]));
    }

    NSData *blobData = nil;
    id rawPts = body[@"points"];
    if ([rawPts isKindOfClass:[NSArray class]]) {
        NSArray *ptsArr = (NSArray *)rawPts;
        if (ptsArr.count == 0 || ptsArr.count > K93_INK_MAX_POINTS) {
            k93_send_error(fd, 400, "Bad Request", @"points array must contain 1..16384 points");
            return;
        }
        K93InkPoint *rawBuf = (K93InkPoint *)malloc(ptsArr.count * sizeof(K93InkPoint));
        K93InkPoint *simpBuf = (K93InkPoint *)malloc(ptsArr.count * sizeof(K93InkPoint));
        if (!rawBuf || !simpBuf) {
            free(rawBuf);
            free(simpBuf);
            k93_send_error(fd, 500, "Internal Server Error", @"Out of memory");
            return;
        }
        size_t validCount = 0;
        for (id item in ptsArr) {
            float x = 0.0f, y = 0.0f;
            BOOL parsed = NO;
            if ([item isKindOfClass:[NSArray class]] && [(NSArray *)item count] >= 2) {
                NSArray *pair = (NSArray *)item;
                if ([pair[0] isKindOfClass:[NSNumber class]] && [pair[1] isKindOfClass:[NSNumber class]]) {
                    x = [(NSNumber *)pair[0] floatValue];
                    y = [(NSNumber *)pair[1] floatValue];
                    parsed = YES;
                }
            } else if ([item isKindOfClass:[NSDictionary class]]) {
                NSDictionary *pd = (NSDictionary *)item;
                if ([pd[@"x"] isKindOfClass:[NSNumber class]] && [pd[@"y"] isKindOfClass:[NSNumber class]]) {
                    x = [pd[@"x"] floatValue];
                    y = [pd[@"y"] floatValue];
                    parsed = YES;
                }
            }
            if (parsed && isfinite(x) && isfinite(y)) {
                rawBuf[validCount].x = fmaxf(0.0f, fminf(1.0f, x));
                rawBuf[validCount].y = fmaxf(0.0f, fminf(1.0f, y));
                validCount++;
            }
        }
        if (validCount == 0) {
            free(rawBuf);
            free(simpBuf);
            k93_send_error(fd, 400, "Bad Request", @"No valid stroke points provided");
            return;
        }
        size_t simpCount = (validCount > 2)
            ? k93_ink_rdp_simplify(rawBuf, validCount, 0.0008f, simpBuf, ptsArr.count)
            : 0;
        const K93InkPoint *finalPts = (simpCount > 0) ? simpBuf : rawBuf;
        size_t finalCount = (simpCount > 0) ? simpCount : validCount;

        size_t blobSz = k93_ink_blob_size_for_points(finalCount);
        uint8_t *blobMem = (blobSz > 0) ? (uint8_t *)malloc(blobSz) : NULL;
        if (blobMem && k93_ink_encode_blob(finalPts, finalCount, blobMem, blobSz) == blobSz) {
            blobData = [NSData dataWithBytesNoCopy:blobMem length:blobSz freeWhenDone:YES];
        } else {
            free(blobMem);
        }
        free(rawBuf);
        free(simpBuf);
    } else if ([body[@"pointsBlobBase64"] isKindOfClass:[NSString class]] ||
               [body[@"points_blob_b64"] isKindOfClass:[NSString class]]) {
        NSString *b64 = body[@"pointsBlobBase64"] ?: body[@"points_blob_b64"];
        NSData *dec = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
        size_t cnt = 0;
        if (dec.length >= K93_INK_BLOB_HEADER_SIZE &&
            k93_ink_blob_point_count(dec.bytes, dec.length, &cnt) == 0 && cnt > 0) {
            blobData = dec;
        }
    } else if ([body[@"pointsHex"] isKindOfClass:[NSString class]] ||
               [body[@"points_hex"] isKindOfClass:[NSString class]]) {
        NSString *hx = body[@"pointsHex"] ?: body[@"points_hex"];
        size_t maxLen = (hx.length / 2) + 1;
        uint8_t *buf = (uint8_t *)malloc(maxLen);
        if (buf) {
            size_t decodedLen = k93_ink_hex_to_blob(hx.UTF8String, buf, maxLen);
            size_t cnt = 0;
            if (decodedLen >= K93_INK_BLOB_HEADER_SIZE &&
                k93_ink_blob_point_count(buf, decodedLen, &cnt) == 0 && cnt > 0) {
                blobData = [NSData dataWithBytes:buf length:decodedLen];
            }
            free(buf);
        }
    }

    if (blobData.length < K93_INK_BLOB_HEADER_SIZE) {
        k93_send_error(fd, 400, "Bad Request", @"Valid points array or K93INK01 points blob required");
        return;
    }

    K93PageDrawing *saved = [[self activeDatabase] insertDrawingForBookId:book.bookId
                                                                pageIndex:pageIndex
                                                                     tool:tool
                                                                colorARGB:colorARGB
                                                                widthNorm:widthNorm
                                                               pointsBlob:blobData];
    if (!saved || saved.drawingId <= 0) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to save vector ink drawing");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"drawing": k93_drawing_to_web_json(saved)
    });
}

- (void)handleDeleteBookDrawingFD:(int)fd
                   bookIdentifier:(NSString *)bookIdentifier
                      strokeIdStr:(NSString *)strokeIdStr {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    if (!k93_is_bounded_digits(strokeIdStr, 18)) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid stroke id");
        return;
    }
    int64_t sid = [strokeIdStr longLongValue];
    if (![[self activeDatabase] deleteDrawingWithId:sid forBookId:book.bookId]) {
        k93_send_error(fd, 404, "Not Found", @"Drawing stroke not found");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"deleted": @(sid)});
}

- (void)handleClearBookDrawingsFD:(int)fd
                   bookIdentifier:(NSString *)bookIdentifier
                      queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    K93Book *book = [self resolveBookForIdentifier:bookIdentifier];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }
    K93Database *db = [self activeDatabase];
    NSString *pageStr = queryParams[@"page"];
    if (pageStr.length > 0) {
        if (!k93_is_bounded_digits(pageStr, 7)) {
            k93_send_error(fd, 400, "Bad Request", @"Invalid page parameter");
            return;
        }
        NSInteger pg = [pageStr integerValue];
        [db clearDrawingsForBookId:book.bookId pageIndex:pg];
        k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"clearedPage": @(pg)});
        return;
    }
    [db clearAllDrawingsForBookId:book.bookId];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"clearedAll": @YES});
}

#pragma mark - Certificates & Future-Proofing API (/api/certs)

- (NSDictionary<NSString *, id> *)currentCertsStatusPayload {
    K93CABundleMetadata *meta = [K93HTTPClient currentCABundleMetadata];
    NSMutableDictionary<NSString *, id> *out = [[meta toJSONDictionary] mutableCopy] ?: [NSMutableDictionary dictionary];
    BOOL usingOverride = (meta.source == K93CABundleSourceUserUpdated || meta.hasUserBundle);
    out[@"ok"] = @YES;
    out[@"usingUserOverride"] = @(usingOverride);
    out[@"source"] = meta.sourceDisplayName ?: @"Bundled";
    out[@"loadedRootCACount"] = @(meta.certCount);
    out[@"rootCACount"] = @(meta.certCount);
    out[@"bundledRootCACount"] = @(meta.bundledCertCount);
    out[@"extraCertCount"] = @(meta.extraCertCount);
    out[@"customFileCount"] = @(meta.extraCertFiles.count);
    out[@"extraCertFiles"] = meta.extraCertFiles ?: @[];
    out[@"tlsBackend"] = [K93HTTPClient tlsBackendDescription] ?: @"Embedded Mbed TLS";
    out[@"lastUpdatedISO"] = meta.lastUpdatedDate
        ? K93FormatISOTimestamp([meta.lastUpdatedDate timeIntervalSince1970])
        : @"Built-in Mozilla bundle";
    out[@"defaultBundleURL"] = [K93HTTPClient caBundleUpdateURL] ?: [K93HTTPClient defaultCABundleURLString];
    return out;
}

- (void)handleGetCertsFD:(int)fd {
    k93_send_json_obj(fd, 200, "OK", [self currentCertsStatusPayload]);
}

- (void)handleUploadCertsFD:(int)fd
                    headers:(NSDictionary<NSString *, NSString *> *)headers
                initialBody:(const uint8_t *)initialBody
             initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    long long contentLength = [clStr longLongValue];
    if (contentLength <= 0 || contentLength > K93_HTTP_MAX_CERT_BYTES) {
        k93_send_error(fd, 413, "Payload Too Large", @"Certificate PEM payload exceeds 4 MiB limit");
        return;
    }

    NSData *pemData = nil;
    NSString *targetFileName = nil;
    NSString *ct = headers[@"content-type"] ?: @"";
    char boundary[K93_MULTIPART_MAX_BOUNDARY];
    NSFileManager *fm = [NSFileManager defaultManager];

    if (k93r_multipart_extract_boundary(ct.UTF8String, boundary, sizeof(boundary)) == K93_MP_OK) {
        NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_cert_%d_%u", getpid(), arc4random()]];
        if (![fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil]) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to create cert staging dir");
            return;
        }
        k93_multipart_parser_t *parser = k93_multipart_create(boundary, tmpDir.UTF8String, NULL);
        if (!parser) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Cert multipart parser init failed");
            return;
        }
        k93_mp_status_t status = K93_MP_OK;
        long long remaining = contentLength;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            status = k93r_multipart_feed(parser, initialBody, take);
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && remaining > 0 && status == K93_MP_OK) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; status = K93_MP_ERR_IO; break; }
            if (n == 0) break;
            remaining -= n;
            status = k93r_multipart_feed(parser, ioBuf, (size_t)n);
        }
        free(ioBuf);
        if (status == K93_MP_OK) status = k93r_multipart_finish(parser);
        if (status == K93_MP_DONE && k93_multipart_files_completed(parser) > 0) {
            const char *saved = k93_multipart_last_saved_path(parser);
            if (saved && saved[0]) {
                pemData = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:saved]];
            }
        }
        k93_multipart_destroy(parser);
        [fm removeItemAtPath:tmpDir error:nil];
    } else {
        int errCode = 0;
        pemData = [self readSmallBodyFromFD:fd
                                    headers:headers
                                initialBody:initialBody
                             initialBodyLen:initialBodyLen
                                   maxBytes:(size_t)K93_HTTP_MAX_CERT_BYTES
                                 statusCode:&errCode];
    }

    if (pemData.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"Empty or incomplete PEM certificate upload");
        return;
    }

    K93CABundleInfo caInfo;
    memset(&caInfo, 0, sizeof(caInfo));
    int valStatus = k93_ca_validate_pem(pemData.bytes, pemData.length, &caInfo);
    if (valStatus != K93_CA_OK) {
        NSString *msg = caInfo.error_message[0]
            ? [NSString stringWithUTF8String:caInfo.error_message]
            : @"Invalid PEM certificate bundle";
        k93_send_error(fd, 400, "Bad Request", msg);
        return;
    }

    NSString *rawTarget = headers[@"x-k93-cert-filename"];
    if (rawTarget.length > 0 && rawTarget.length <= 120) {
        NSString *dec = [rawTarget stringByRemovingPercentEncoding];
        if (dec.length > 4 && [dec.lowercaseString hasSuffix:@".pem"] &&
            ![dec hasPrefix:@"."] &&
            [dec rangeOfString:@"/"].location == NSNotFound &&
            [dec rangeOfString:@"\\"].location == NSNotFound &&
            [dec rangeOfString:@".."].location == NSNotFound &&
            [dec rangeOfString:@":"].location == NSNotFound) {
            char san[K93_MULTIPART_MAX_FILENAME];
            if (k93_multipart_sanitize_filename(dec.UTF8String, san, sizeof(san)) == K93_MP_OK) {
                NSString *safeName = [NSString stringWithUTF8String:san];
                if ([safeName isEqualToString:dec]) {
                    targetFileName = safeName;
                }
            }
        }
    }

    NSInteger installedCount = 0;
    NSError *instErr = nil;
    if (![K93HTTPClient installCABundlePEMData:pemData
                                      fileName:targetFileName
                                     certCount:&installedCount
                                         error:&instErr]) {
        k93_send_error(fd, 400, "Bad Request", instErr.localizedDescription ?: @"Failed to install CA bundle");
        return;
    }

    NSMutableDictionary *resp = [[self currentCertsStatusPayload] mutableCopy];
    resp[@"installedCertCount"] = @(installedCount);
    resp[@"validatedCertCount"] = @(caInfo.cert_count);
    k93_send_json_obj(fd, 200, "OK", resp);
}

- (void)handleRefreshMozillaCertsFD:(int)fd
                            headers:(NSDictionary<NSString *, NSString *> *)headers
                        initialBody:(const uint8_t *)initialBody
                     initialBodyLen:(size_t)initialBodyLen {
    NSString *customURL = nil;
    if (headers[@"content-length"] && [headers[@"content-length"] longLongValue] > 0) {
        NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
        if (!body) return;
        if ([body[@"url"] isKindOfClass:[NSString class]] && [body[@"url"] length] > 0) {
            NSString *u = [body[@"url"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (![u.lowercaseString hasPrefix:@"https://"]) {
                k93_send_error(fd, 400, "Bad Request", @"CA bundle refresh URL must use https://");
                return;
            }
            customURL = u;
        }
    }

    struct timeval tv;
    tv.tv_sec = 90;
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL ok = NO;
    __block NSInteger cnt = 0;
    __block NSError *updErr = nil;

    [[K93HTTPClient sharedClient] updateCABundleFromURL:customURL
                                             completion:^(BOOL success, NSInteger certCount, NSError * _Nullable error) {
        ok = success;
        cnt = certCount;
        updErr = error;
        dispatch_semaphore_signal(sem);
    }];

    long waitRes = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(90.0 * NSEC_PER_SEC)));
    if (waitRes != 0) {
        k93_send_error(fd, 504, "Gateway Timeout", @"CA bundle refresh timed out");
        return;
    }
    if (!ok) {
        k93_send_error(fd, 502, "Bad Gateway", updErr.localizedDescription ?: @"Failed to refresh Mozilla CA bundle");
        return;
    }

    NSMutableDictionary *resp = [[self currentCertsStatusPayload] mutableCopy];
    resp[@"refreshedCertCount"] = @(cnt);
    k93_send_json_obj(fd, 200, "OK", resp);
}

- (void)handleResetCertsFD:(int)fd {
    NSError *err = nil;
    if (![K93HTTPClient resetToBundledCABundleIncludingExtras:YES error:&err]) {
        k93_send_error(fd, 500, "Internal Server Error", err.localizedDescription ?: @"Failed to reset CA bundle");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", [self currentCertsStatusPayload]);
}

#pragma mark - Local KOReader OPDS & kosync Endpoints (/opds, /users, /syncs)

- (void)handleUpdateLocalKOReaderSyncFD:(int)fd
                                headers:(NSDictionary<NSString *, NSString *> *)headers
                            initialBody:(const uint8_t *)initialBody
                         initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;
    if (![body[@"enabled"] isKindOfClass:[NSNumber class]]) {
        k93_send_error(fd, 400, "Bad Request", @"enabled boolean required");
        return;
    }
    BOOL en = [body[@"enabled"] boolValue];
    self.localKOReaderSyncEnabled = en;
    [K93WiFiServer setSavedLocalKOReaderSyncEnabled:en];
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"enabled": @(en),
        @"opdsURL": [self opdsURLString],
        @"kosyncURL": [self kosyncURLString]
    });
}

- (NSString *)baseURLForHostHeader:(nullable NSString *)hostHeader {
    if (hostHeader.length > 0) {
        return [NSString stringWithFormat:@"http://%@", hostHeader];
    }
    return [self serverURLString];
}

- (void)handleLocalOPDSRootFD:(int)fd hostHeader:(nullable NSString *)hostHeader {
    NSArray<K93Book *> *books = [[self activeDatabase] allBooksSortedBy:K93SortOrderRecent searchQuery:nil] ?: @[];
    NSString *baseURL = [self baseURLForHostHeader:hostHeader];
    double nowEpoch = [[NSDate date] timeIntervalSince1970];
    size_t xmlLen = 0;
    char *xml = k93_koreader_build_opds_root(baseURL.UTF8String,
                                             "K93Reader Library",
                                             books.count,
                                             nowEpoch,
                                             &xmlLen);
    if (!xml) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to build OPDS catalog");
        return;
    }
    k93_send_response(fd, 200, "OK", K93_OPDS_MIME_NAV, xml, xmlLen);
    free(xml);
}

- (void)handleLocalOPDSOpenSearchFD:(int)fd hostHeader:(nullable NSString *)hostHeader {
    NSString *baseURL = [self baseURLForHostHeader:hostHeader];
    size_t xmlLen = 0;
    char *xml = k93_koreader_build_opds_opensearch(baseURL.UTF8String, "K93Reader", &xmlLen);
    if (!xml) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to build OpenSearch descriptor");
        return;
    }
    k93_send_response(fd, 200, "OK", K93_OPDS_MIME_OS, xml, xmlLen);
    free(xml);
}

- (void)handleLocalOPDSBooksFD:(int)fd
                    hostHeader:(nullable NSString *)hostHeader
                   searchQuery:(nullable NSString *)searchQuery {
    NSString *cleanQuery = [searchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<K93Book *> *books = [[self activeDatabase] allBooksSortedBy:K93SortOrderTitle
                                                            searchQuery:(cleanQuery.length > 0 ? cleanQuery : nil)] ?: @[];
    NSMutableArray<K93Book *> *validBooks = [NSMutableArray arrayWithCapacity:books.count];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (K93Book *b in books) {
        if (b.bookId > 0 && b.filePath.length > 0 &&
            [self isFilePathStrictlyInsideLibraryRoot:b.filePath] &&
            [fm fileExistsAtPath:b.filePath]) {
            [validBooks addObject:b];
        }
    }

    size_t cnt = validBooks.count;
    K93KOReaderOPDSBook *cBooks = (cnt > 0) ? (K93KOReaderOPDSBook *)calloc(cnt, sizeof(K93KOReaderOPDSBook)) : NULL;
    if (cnt > 0 && !cBooks) {
        k93_send_error(fd, 500, "Internal Server Error", @"Out of memory");
        return;
    }
    NSMutableArray<NSString *> *retainedStrings = [NSMutableArray arrayWithCapacity:cnt * 4];
    for (size_t i = 0; i < cnt; i++) {
        K93Book *b = validBooks[i];
        NSString *title = b.title.length > 0 ? b.title : (b.fileName ?: @"Book");
        NSString *author = b.author ?: @"";
        NSString *fmt = K93BookFormatBadgeTitle(b.format);
        NSString *lang = b.language ?: @"";
        NSString *ser = b.seriesName ?: @"";
        [retainedStrings addObject:title];
        [retainedStrings addObject:author];
        [retainedStrings addObject:fmt];
        [retainedStrings addObject:lang];
        [retainedStrings addObject:ser];

        cBooks[i].id = b.bookId;
        cBooks[i].title = title.UTF8String;
        cBooks[i].author = author.UTF8String;
        cBooks[i].format = fmt.UTF8String;
        cBooks[i].language = lang.length > 0 ? lang.UTF8String : NULL;
        cBooks[i].series_name = ser.length > 0 ? ser.UTF8String : NULL;
        cBooks[i].series_index = b.seriesIndex;
        cBooks[i].summary = NULL;
        cBooks[i].file_size = b.fileSize;
        cBooks[i].updated_epoch = (b.fileMtime > 0.0) ? b.fileMtime : b.addedAt;
        cBooks[i].has_cover = (b.coverCachePath.length > 0 && [fm fileExistsAtPath:b.coverCachePath]);
    }

    NSString *baseURL = [self baseURLForHostHeader:hostHeader];
    NSString *feedId = cleanQuery.length > 0 ? @"urn:k93reader:opds:search" : @"urn:k93reader:opds:all";
    NSString *feedTitle = cleanQuery.length > 0
        ? [NSString stringWithFormat:@"Search: %@", cleanQuery]
        : @"All Books on iPad";
    NSString *selfHref = cleanQuery.length > 0
        ? [NSString stringWithFormat:@"/opds/search?q=%@",
           [cleanQuery stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]] ?: cleanQuery]
        : @"/opds/all";
    double nowEpoch = [[NSDate date] timeIntervalSince1970];
    size_t xmlLen = 0;
    char *xml = k93_koreader_build_opds_books(baseURL.UTF8String,
                                              feedId.UTF8String,
                                              feedTitle.UTF8String,
                                              selfHref.UTF8String,
                                              cBooks,
                                              cnt,
                                              nowEpoch,
                                              &xmlLen);
    free(cBooks);
    (void)retainedStrings;

    if (!xml) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to build OPDS books feed");
        return;
    }
    k93_send_response(fd, 200, "OK", K93_OPDS_MIME_ACQ, xml, xmlLen);
    free(xml);
}

static bool k93_kosync_cb_lookup_book(void *user_ctx,
                                      const char *document_md5,
                                      K93KoSyncProgressRecord *out_record) {
    if (!user_ctx || !document_md5 || !out_record) return false;
    K93WiFiServer *srv = (__bridge K93WiFiServer *)user_ctx;
    NSString *md5 = [NSString stringWithUTF8String:document_md5];
    if (md5.length == 0) return false;
    K93Book *book = [[srv activeDatabase] bookForPartialMD5:md5];
    if (!book || book.bookId <= 0) return false;

    memset(out_record, 0, sizeof(*out_record));
    snprintf(out_record->document, sizeof(out_record->document), "%s", document_md5);
    snprintf(out_record->progress, sizeof(out_record->progress), "%ld", (long)(book.currentPage + 1));
    out_record->percentage = fmax(0.0, fmin(1.0, book.progress));
    snprintf(out_record->device, sizeof(out_record->device), "K93Reader iPad");
    NSString *devId = [[K93KoSyncClient sharedClient] deviceId] ?: @"k93reader-ipad";
    snprintf(out_record->device_id, sizeof(out_record->device_id), "%s", devId.UTF8String);
    out_record->timestamp = (int64_t)(book.lastOpened > 0.0 ? book.lastOpened : book.addedAt);
    return true;
}

static bool k93_kosync_cb_update_book(void *user_ctx,
                                      const K93KoSyncProgressRecord *record) {
    if (!user_ctx || !record || record->document[0] == '\0') return false;
    K93WiFiServer *srv = (__bridge K93WiFiServer *)user_ctx;
    NSString *md5 = [NSString stringWithUTF8String:record->document];
    if (md5.length == 0) return false;
    K93Database *db = [srv activeDatabase];
    K93Book *book = [db bookForPartialMD5:md5];
    if (!book || book.bookId <= 0) return false;

    double pct = fmax(0.0, fmin(1.0, record->percentage));
    NSInteger newPage = book.currentPage;
    if (record->progress[0] >= '0' && record->progress[0] <= '9') {
        char *endp = NULL;
        long p1 = strtol(record->progress, &endp, 10);
        if (endp && *endp == '\0' && p1 >= 1) {
            newPage = (NSInteger)(p1 - 1);
            if (book.totalPages > 0 && newPage >= book.totalPages) {
                newPage = book.totalPages - 1;
            }
        }
    } else if (book.totalPages > 1) {
        newPage = (NSInteger)llround(pct * (double)(book.totalPages - 1));
    }

    BOOL ok = [db updateProgressForBookId:book.bookId
                              currentPage:MAX(0, newPage)
                               totalPages:book.totalPages
                           currentChapter:book.currentChapter
                               charOffset:book.charOffset
                                 progress:pct];
    if (ok) {
        if (pct >= 0.995 && book.readingStatus != K93ReadingStatusFinished) {
            [db updateReadingStatus:K93ReadingStatusFinished forBookId:book.bookId];
        } else if (pct > 0.005 && book.readingStatus == K93ReadingStatusUnread) {
            [db updateReadingStatus:K93ReadingStatusReading forBookId:book.bookId];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
        });
    }
    return ok ? true : false;
}

static void k93_kosync_cb_user_created(void *user_ctx,
                                       const char *username,
                                       const char *password_md5) {
    (void)user_ctx;
    if (!username || !password_md5 || !username[0] || !password_md5[0]) return;
    NSString *u = [NSString stringWithUTF8String:username];
    NSString *p = [NSString stringWithUTF8String:password_md5];
    if (u.length == 0 || p.length == 0) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *map = [[ud dictionaryForKey:kK93LocalKoSyncUsersPrefKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    map[u] = p;
    [ud setObject:map forKey:kK93LocalKoSyncUsersPrefKey];
    [ud synchronize];
}

static const char *k93_http_status_text(int code) {
    switch (code) {
        case 200: return "OK";
        case 201: return "Created";
        case 400: return "Bad Request";
        case 401: return "Unauthorized";
        case 403: return "Forbidden";
        case 404: return "Not Found";
        case 405: return "Method Not Allowed";
        case 409: return "Conflict";
        default:  return "Internal Server Error";
    }
}

- (void)handleLocalKoSyncFD:(int)fd
                     method:(NSString *)method
                       path:(NSString *)path
                    headers:(NSDictionary<NSString *, NSString *> *)headers
                initialBody:(const uint8_t *)initialBody
             initialBodyLen:(size_t)initialBodyLen {
    NSData *bodyData = nil;
    if ([method isEqualToString:@"POST"] || [method isEqualToString:@"PUT"]) {
        int errCode = 0;
        bodyData = [self readSmallBodyFromFD:fd
                                     headers:headers
                                 initialBody:initialBody
                              initialBodyLen:initialBodyLen
                                    maxBytes:K93_HTTP_MAX_JSON_BODY
                                  statusCode:&errCode];
        if (!bodyData) {
            if (errCode == 413) {
                k93_send_error(fd, 413, "Payload Too Large", @"Request body too large");
            } else {
                k93_send_error(fd, 400, "Bad Request", @"Failed to read request body");
            }
            return;
        }
    }

    NSString *authUser = headers[@"x-auth-user"];
    NSString *authKey = headers[@"x-auth-key"];
    int64_t nowEpoch = (int64_t)[[NSDate date] timeIntervalSince1970];

    K93KoSyncCallbacks cbs;
    memset(&cbs, 0, sizeof(cbs));
    cbs.user_ctx = (__bridge void *)self;
    cbs.lookup_book_progress = k93_kosync_cb_lookup_book;
    cbs.update_book_progress = k93_kosync_cb_update_book;
    cbs.on_user_created = k93_kosync_cb_user_created;

    __block K93KoSyncHTTPResponse resp;
    memset(&resp, 0, sizeof(resp));
    __block bool matched = false;

    dispatch_sync(_kosyncQueue, ^{
        matched = k93_kosync_handle_request(&self->_kosyncEngine,
                                            method.UTF8String,
                                            path.UTF8String,
                                            authUser ? authUser.UTF8String : NULL,
                                            authKey ? authKey.UTF8String : NULL,
                                            bodyData.length > 0 ? (const char *)bodyData.bytes : NULL,
                                            bodyData.length,
                                            nowEpoch,
                                            &cbs,
                                            &resp);
    });

    if (!matched) {
        k93_send_error(fd, 404, "Not Found", @"not found");
        return;
    }

    int code = (resp.status_code > 0) ? resp.status_code : 500;
    const char *ct = resp.content_type ? resp.content_type : "application/json; charset=utf-8";
    k93_send_response(fd, code, k93_http_status_text(code), ct, resp.body, resp.body_len);
    [K93ReaderTelemetry recordKoSyncOperation:@"local_server"
                                    serverURL:[self kosyncURLString]
                                   statusCode:code
                                   durationMs:0.0
                                      success:(code >= 200 && code < 300)
                                       detail:[NSString stringWithFormat:@"Local kosync %@ %@ -> %d", method, path, code]];
    k93_kosync_response_free(&resp);
}

#pragma mark - Read-Only Deep Telemetry Endpoints (/api/telemetry/*)

- (NSInteger)handleTelemetryFD:(int)fd
                        method:(NSString *)method
                          path:(NSString *)path
                         query:(nullable NSString *)query {
    NSInteger statusCode = 404;
    NSString *contentType = nil;
    NSString *filename = nil;
    NSData *body = nil;

    BOOL isHead = [method isEqualToString:@"HEAD"];
    NSString *dispatchMethod = isHead ? @"GET" : method;

    BOOL matched = [[K93ReaderTelemetry recorder] handleHTTPMethod:dispatchMethod
                                                              path:path
                                                             query:query
                                                        statusCode:&statusCode
                                                       contentType:&contentType
                                                          filename:&filename
                                                      responseBody:&body];
    if (!matched) {
        k93_send_error(fd, 404, "Not Found", @"telemetry endpoint not found");
        return 404;
    }

    int code = (int)(statusCode > 0 ? statusCode : 500);
    const char *ct = (contentType.length > 0) ? contentType.UTF8String : "application/json; charset=utf-8";
    NSString *extra = nil;
    if (filename.length > 0) {
        NSString *safeName = k93_sanitize_disposition_filename(filename);
        if (safeName.length > 0) {
            extra = [NSString stringWithFormat:@"Content-Disposition: attachment; filename=\"%@\"\r\n", safeName];
        }
    }
    if (code == 405) {
        extra = extra
            ? [extra stringByAppendingString:@"Allow: GET, HEAD\r\n"]
            : @"Allow: GET, HEAD\r\n";
    }

    if (isHead) {
        char hdr[1024];
        int hlen = snprintf(hdr, sizeof(hdr),
                            "HTTP/1.1 %d %s\r\n"
                            "Content-Type: %s\r\n"
                            "Content-Length: %zu\r\n"
                            "Connection: close\r\n"
                            "Cache-Control: no-store\r\n"
                            "%s"
                            "\r\n",
                            code, k93_http_status_text(code), ct,
                            (size_t)body.length,
                            extra ? extra.UTF8String : "");
        if (hlen > 0 && (size_t)hlen < sizeof(hdr)) {
            k93_send_all(fd, hdr, (size_t)hlen);
        }
        return code;
    }

    k93_send_response_extra(fd, code, k93_http_status_text(code), ct,
                            extra ? extra.UTF8String : NULL,
                            body.bytes, body.length);
    return code;
}

#pragma mark - Network Address Helpers

- (NSString *)serverURLString {
    NSString *host = self.loopbackOnly ? @"127.0.0.1" : ([K93WiFiServer deviceWiFiIPAddress] ?: @"127.0.0.1");
    return [NSString stringWithFormat:@"http://%@:%u", host, (unsigned)self.boundPort];
}

- (NSString *)opdsURLString {
    return [[self serverURLString] stringByAppendingString:@"/opds"];
}

- (NSString *)kosyncURLString {
    return [self serverURLString];
}

+ (nullable NSString *)deviceWiFiIPAddress {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0 || !interfaces) {
        return nil;
    }

    NSString *en0Addr = nil;
    NSString *fallbackAddr = nil;

    for (struct ifaddrs *cur = interfaces; cur != NULL; cur = cur->ifa_next) {
        if (!cur->ifa_addr || cur->ifa_addr->sa_family != AF_INET) continue;
        if (!(cur->ifa_flags & IFF_UP) || (cur->ifa_flags & IFF_LOOPBACK)) continue;

        char ipBuf[INET_ADDRSTRLEN];
        const struct sockaddr_in *sin = (const struct sockaddr_in *)cur->ifa_addr;
        if (!inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf))) continue;

        NSString *ifName = [NSString stringWithUTF8String:cur->ifa_name ?: ""];
        NSString *ipStr = [NSString stringWithUTF8String:ipBuf];
        if ([ifName isEqualToString:@"en0"]) {
            en0Addr = ipStr;
            break;
        } else if (!fallbackAddr && [ifName hasPrefix:@"en"]) {
            fallbackAddr = ipStr;
        }
    }

    freeifaddrs(interfaces);
    return en0Addr ?: fallbackAddr;
}

+ (nullable NSString *)sanitizeRelativeUploadPath:(nullable NSString *)rawPath
                                    derivedSeries:(NSString * _Nullable * _Nullable)outSeriesName {
    if (outSeriesName) *outSeriesName = @"";
    if (!rawPath || rawPath.length == 0) {
        return @"";
    }

    NSString *trimmed = [rawPath stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return @"";
    }
    if (trimmed.length > 512) {
        return nil;
    }

    /* Decode percent-encoding once; reject invalid percent sequences. */
    NSString *decoded = [trimmed stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 512) {
        return nil;
    }

    /* Reject absolute paths, home-relative paths, drive prefixes, and control characters. */
    if ([trimmed hasPrefix:@"/"] || [trimmed hasPrefix:@"\\"] || [trimmed hasPrefix:@"~"] ||
        [decoded hasPrefix:@"/"] || [decoded hasPrefix:@"\\"] || [decoded hasPrefix:@"~"] ||
        [decoded rangeOfString:@":"].location != NSNotFound) {
        return nil;
    }
    for (NSUInteger i = 0; i < decoded.length; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (c < 0x20 || c == 0x7F) {
            return nil;
        }
    }

    NSString *normalized = [decoded stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    NSArray<NSString *> *rawParts = [normalized componentsSeparatedByString:@"/"];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:rawParts.count];
    for (NSString *p in rawParts) {
        if (p.length == 0) continue;
        if ([p isEqualToString:@"."] || [p isEqualToString:@".."] || [p hasPrefix:@"."]) {
            return nil;
        }
        [parts addObject:p];
    }

    if (parts.count == 0) {
        return @"";
    }
    if (parts.count > 9) {
        return nil;
    }

    /* If the trailing component is a supported book filename (e.g. webkitRelativePath), strip it to keep directory path. */
    NSString *lastComp = parts.lastObject;
    if (K93BookFormatFromPath(lastComp) != K93BookFormatUnknown) {
        [parts removeLastObject];
    }
    if (parts.count == 0) {
        return @"";
    }

    NSMutableArray<NSString *> *cleanDirs = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *dir in parts) {
        char san[K93_MULTIPART_MAX_FILENAME];
        if (k93_multipart_sanitize_filename(dir.UTF8String, san, sizeof(san)) != K93_MP_OK) {
            return nil;
        }
        NSString *safeDir = [NSString stringWithUTF8String:san];
        if (safeDir.length == 0 || [safeDir isEqualToString:@"."] || [safeDir isEqualToString:@".."] || [safeDir hasPrefix:@"."]) {
            return nil;
        }
        [cleanDirs addObject:safeDir];
    }

    if (outSeriesName) {
        *outSeriesName = cleanDirs.lastObject ?: @"";
    }
    return [cleanDirs componentsJoinedByString:@"/"];
}

+ (nullable NSString *)sanitizeDictionaryFilename:(nullable NSString *)rawFilename {
    if (!rawFilename || rawFilename.length == 0 || rawFilename.length > 200) {
        return nil;
    }
    NSString *decoded = [rawFilename stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 200) {
        return nil;
    }
    if ([rawFilename hasPrefix:@"."] || [decoded hasPrefix:@"."] ||
        [rawFilename rangeOfString:@"/"].location != NSNotFound ||
        [rawFilename rangeOfString:@"\\"].location != NSNotFound ||
        [rawFilename rangeOfString:@".."].location != NSNotFound ||
        [decoded rangeOfString:@"/"].location != NSNotFound ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@".."].location != NSNotFound ||
        [decoded rangeOfString:@":"].location != NSNotFound) {
        return nil;
    }
    for (NSUInteger i = 0; i < decoded.length; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (c < 0x20 || c == 0x7F) {
            return nil;
        }
    }

    char san[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(decoded.UTF8String, san, sizeof(san)) != K93_MP_OK) {
        return nil;
    }
    NSString *safeName = [NSString stringWithUTF8String:san];
    if (safeName.length == 0 || ![safeName isEqualToString:decoded] || [safeName hasPrefix:@"."]) {
        return nil;
    }
    if (![K93StarDictManager isAllowedDictionaryFilename:safeName]) {
        return nil;
    }
    return safeName;
}

+ (nullable NSString *)sanitizeDictionaryBasename:(nullable NSString *)rawBasename {
    if (!rawBasename || rawBasename.length == 0 || rawBasename.length > 180) {
        return nil;
    }
    NSString *decoded = [rawBasename stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 180) {
        return nil;
    }
    if ([decoded hasPrefix:@"."] ||
        [decoded rangeOfString:@"/"].location != NSNotFound ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@".."].location != NSNotFound ||
        [decoded rangeOfString:@":"].location != NSNotFound) {
        return nil;
    }
    for (NSUInteger i = 0; i < decoded.length; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (c < 0x20 || c == 0x7F) {
            return nil;
        }
    }

    char san[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(decoded.UTF8String, san, sizeof(san)) != K93_MP_OK) {
        return nil;
    }
    NSString *safeBase = [NSString stringWithUTF8String:san];
    if (safeBase.length == 0 || ![safeBase isEqualToString:decoded] || [safeBase hasPrefix:@"."]) {
        return nil;
    }
    return safeBase;
}

+ (nullable NSString *)sanitizeFontFilename:(nullable NSString *)rawFilename {
    if (!rawFilename || rawFilename.length == 0 || rawFilename.length > 200) {
        return nil;
    }
    NSString *decoded = [rawFilename stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 200) {
        return nil;
    }
    if ([rawFilename hasPrefix:@"."] || [decoded hasPrefix:@"."] ||
        [rawFilename rangeOfString:@"/"].location != NSNotFound ||
        [rawFilename rangeOfString:@"\\"].location != NSNotFound ||
        [rawFilename rangeOfString:@".."].location != NSNotFound ||
        [decoded rangeOfString:@"/"].location != NSNotFound ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@".."].location != NSNotFound ||
        [decoded rangeOfString:@":"].location != NSNotFound) {
        return nil;
    }
    for (NSUInteger i = 0; i < decoded.length; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (c < 0x20 || c == 0x7F) {
            return nil;
        }
    }

    char san[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(decoded.UTF8String, san, sizeof(san)) != K93_MP_OK) {
        return nil;
    }
    NSString *safeName = [NSString stringWithUTF8String:san];
    if (safeName.length == 0 || ![safeName isEqualToString:decoded] || [safeName hasPrefix:@"."]) {
        return nil;
    }
    NSString *lower = safeName.lowercaseString;
    if (!([lower hasSuffix:@".ttf"] || [lower hasSuffix:@".otf"])) {
        return nil;
    }
    return safeName;
}

@end
