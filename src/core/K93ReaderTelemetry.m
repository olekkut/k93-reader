#import "K93ReaderTelemetry.h"
#import "net/K93NetClient.h"
#import "../net/K93SecretKeyHelper.h"

#include <mach/mach.h>
#include <sys/resource.h>
#include <libkern/OSAtomic.h>

static NSString * const kK93ReaderDefaultTelemetryBaseDir = @"/var/mobile/Documents/K93Reader";
static NSString * const kK93ReaderAppName                 = @"K93Reader";
static NSString * const kK93ReaderFallbackVersion         = @"1.1.0";

static volatile int32_t g_k93_render_sample_counter = 0;

static NSString *k93_reader_bundle_version(void) {
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if ([ver isKindOfClass:[NSString class]] && ver.length > 0) {
        return ver;
    }
    return kK93ReaderFallbackVersion;
}

static void k93_reader_query_rss(uint64_t *outCurrent, uint64_t *outPeak) {
    uint64_t cur = 0;
    uint64_t peak = 0;

    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        cur = (uint64_t)info.resident_size;
        peak = (uint64_t)info.resident_size_max;
    }

    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
        uint64_t rPeak = (uint64_t)ru.ru_maxrss;
        if (rPeak > peak) {
            peak = rPeak;
        }
    }

    if (outCurrent) *outCurrent = cur;
    if (outPeak) *outPeak = peak;
}

static NSString *k93_reader_truncate(NSString * _Nullable s, NSUInteger maxLen) {
    if (!s || s.length == 0) return @"";
    if (s.length <= maxLen) return s;
    return [s substringToIndex:maxLen];
}

@implementation K93ReaderTelemetry

+ (K93TelemetryRecorder *)recorder {
    return [K93TelemetryRecorder sharedRecorder];
}

+ (void)startFlightRecorder {
    [self startFlightRecorderWithBaseDirectory:nil];
}

+ (void)startFlightRecorderWithBaseDirectory:(nullable NSString *)baseDirectory {
    NSString *baseDir = (baseDirectory.length > 0) ? baseDirectory : kK93ReaderDefaultTelemetryBaseDir;
    NSString *ver = k93_reader_bundle_version();

    K93TelemetryRecorder *rec = [K93TelemetryRecorder configureSharedRecorderWithAppName:kK93ReaderAppName
                                                                              appVersion:ver
                                                                           baseDirectory:baseDir];
    [rec installCrashAndExceptionHandlers];
    [rec startObservingMemoryAndLifecycle];

    /* Wire K93ApplianceKit v2.0.0 HTTP Keep-Alive & TLS resumption telemetry into recorder. */
    [[K93NetClient sharedClient] attachTelemetryRecorder:rec];

    uint64_t curRSS = 0, peakRSS = 0;
    k93_reader_query_rss(&curRSS, &peakRSS);
    [rec recordMetric:K93_TELEMETRY_METRIC_RSS_MB value:((double)curRSS / (1024.0 * 1024.0))];

    [rec startSessionWithMetadata:@{
        @"app": kK93ReaderAppName,
        @"version": ver,
        @"tls_embedded": @([K93NetClient hasEmbeddedTLS]),
        @"rss_mb": @((double)curRSS / (1024.0 * 1024.0))
    }];
}

+ (void)flush {
    [[self recorder] flush];
}

+ (void)endSessionWithReason:(nullable NSString *)reason {
    uint64_t curRSS = 0, peakRSS = 0;
    k93_reader_query_rss(&curRSS, &peakRSS);
    K93NetPoolStatistics *pool = [[K93NetClient sharedClient] poolStatistics];
    NSMutableDictionary<NSString *, id> *meta = [NSMutableDictionary dictionaryWithDictionary:@{
        @"rss_mb": @((double)curRSS / (1024.0 * 1024.0)),
        @"peak_rss_mb": @((double)peakRSS / (1024.0 * 1024.0))
    }];
    if (pool) {
        meta[@"pool_hits"] = @(pool.poolHits);
        meta[@"pool_misses"] = @(pool.poolMisses);
        meta[@"tls_resumed"] = @(pool.tlsSessionHits);
    }
    [[self recorder] endSessionWithReason:(reason ?: @"app_exit") metadata:meta];
}

+ (void)registerSensitiveValue:(nullable NSString *)secret {
    if (secret.length >= 4) {
        [[self recorder] registerEphemeralSecret:secret];
    }
}

+ (NSString *)sanitizedURLSummary:(nullable NSString *)urlString {
    if (urlString.length == 0) return @"";
    const char *raw = urlString.UTF8String;
    if (raw != NULL) {
        char safeBuf[512];
        if (k93_secret_sanitize_url_for_log(raw, safeBuf, sizeof(safeBuf)) == 0) {
            NSString *sanitized = [NSString stringWithUTF8String:safeBuf];
            if (sanitized.length > 0) {
                return k93_reader_truncate(sanitized, 160);
            }
        }
    }
    NSURL *u = [NSURL URLWithString:urlString];
    if (!u || u.host.length == 0) {
        /* Conservative fallback: strip fragment, query, and userinfo */
        NSString *s = urlString;
        NSRange hash = [s rangeOfString:@"#"];
        if (hash.location != NSNotFound) {
            s = [s substringToIndex:hash.location];
        }
        NSRange q = [s rangeOfString:@"?"];
        if (q.location != NSNotFound) {
            s = [s substringToIndex:q.location];
        }
        NSRange at = [s rangeOfString:@"@"];
        if (at.location != NSNotFound) {
            s = [s substringFromIndex:at.location + 1];
        }
        return k93_reader_truncate(s, 160);
    }
    NSString *scheme = u.scheme.lowercaseString ?: @"https";
    NSString *host = u.host.lowercaseString ?: @"";
    NSString *path = (u.path.length > 0) ? u.path : @"/";
    if (u.port != nil) {
        return k93_reader_truncate([NSString stringWithFormat:@"%@://%@:%@%@", scheme, host, u.port, path], 160);
    }
    return k93_reader_truncate([NSString stringWithFormat:@"%@://%@%@", scheme, host, path], 160);
}

+ (void)recordBookOpenFormat:(NSString *)formatName
                       title:(nullable NSString *)title
               fileSizeBytes:(int64_t)fileSizeBytes
                   pageCount:(NSInteger)pageCount
                  durationMs:(double)durationMs
                    cacheHit:(BOOL)cacheHit
                       error:(nullable NSError *)error {
    K93TelemetryRecorder *rec = [self recorder];
    uint64_t curRSS = 0, peakRSS = 0;
    k93_reader_query_rss(&curRSS, &peakRSS);
    double rssMB = (double)curRSS / (1024.0 * 1024.0);
    [rec recordMetric:K93_TELEMETRY_METRIC_RSS_MB value:rssMB];
    if (durationMs >= 0.0) {
        [rec recordMetric:K93_TELEMETRY_METRIC_DECODE_MS value:durationMs];
    }

    K93TelemetryLevel level = error ? K93_TELEMETRY_LEVEL_ERROR : K93_TELEMETRY_LEVEL_INFO;
    NSString *fmt = formatName.length > 0 ? formatName : @"Unknown";
    NSString *safeTitle = k93_reader_truncate(title, 64);
    NSString *msg = error
        ? [NSString stringWithFormat:@"Open %@ failed: %@", fmt, error.localizedDescription ?: @"error"]
        : [NSString stringWithFormat:@"Opened %@ (%ld pages, %.1f ms, cache=%@)",
           fmt, (long)pageCount, durationMs, cacheHit ? @"hit" : @"cold"];

    [rec logLevel:level
         category:(error ? K93_TELEMETRY_CAT_LIFECYCLE : K93_TELEMETRY_CAT_PERF)
        subsystem:@"reader"
            event:(error ? @"book_open_error" : @"book_open")
        errorCode:(int32_t)(error ? error.code : 0)
         sysErrno:0
       durationMs:durationMs
          message:msg
           fields:@{
               @"format": fmt,
               @"title": safeTitle,
               @"size_bytes": @(fileSizeBytes),
               @"pages": @(pageCount),
               @"cache_hit": @(cacheHit),
               @"rss_mb": @(rssMB)
           }];
}

+ (void)recordBookLayoutFormat:(NSString *)formatName
                    totalPages:(NSInteger)totalPages
                      chapters:(NSInteger)chapters
                    durationMs:(double)durationMs
                      cacheHit:(BOOL)cacheHit {
    K93TelemetryRecorder *rec = [self recorder];
    uint64_t curRSS = 0, peakRSS = 0;
    k93_reader_query_rss(&curRSS, &peakRSS);
    double rssMB = (double)curRSS / (1024.0 * 1024.0);
    [rec recordMetric:K93_TELEMETRY_METRIC_RSS_MB value:rssMB];

    NSString *fmt = formatName.length > 0 ? formatName : @"Text";
    [rec logLevel:K93_TELEMETRY_LEVEL_INFO
         category:K93_TELEMETRY_CAT_PERF
        subsystem:@"layout"
            event:@"pagination_complete"
        errorCode:0
         sysErrno:0
       durationMs:durationMs
          message:[NSString stringWithFormat:@"Paginated %@ (%ld pages, %ld chapters, %.1f ms)",
                   fmt, (long)totalPages, (long)chapters, durationMs]
           fields:@{
               @"format": fmt,
               @"pages": @(totalPages),
               @"chapters": @(chapters),
               @"cache_hit": @(cacheHit),
               @"rss_mb": @(rssMB)
           }];
}

+ (void)recordPageRenderFormat:(NSString *)formatName
                     pageIndex:(NSInteger)pageIndex
                    durationMs:(double)durationMs {
    K93TelemetryRecorder *rec = [self recorder];
    if (durationMs >= 0.0) {
        [rec recordMetric:K93_TELEMETRY_METRIC_DECODE_MS value:durationMs];
    }

    int32_t count = OSAtomicIncrement32(&g_k93_render_sample_counter);
    BOOL isSlow = (durationMs >= 60.0);
    if (!isSlow && (count % 25 != 1)) {
        return;
    }

    uint64_t curRSS = 0, peakRSS = 0;
    k93_reader_query_rss(&curRSS, &peakRSS);
    double rssMB = (double)curRSS / (1024.0 * 1024.0);
    [rec recordMetric:K93_TELEMETRY_METRIC_RSS_MB value:rssMB];

    NSString *fmt = formatName.length > 0 ? formatName : @"Page";
    [rec logLevel:(isSlow ? K93_TELEMETRY_LEVEL_WARN : K93_TELEMETRY_LEVEL_DEBUG)
         category:K93_TELEMETRY_CAT_PERF
        subsystem:@"render"
            event:(isSlow ? @"slow_page_render" : @"page_render")
        errorCode:0
         sysErrno:0
       durationMs:durationMs
          message:[NSString stringWithFormat:@"Rendered %@ p.%ld in %.1f ms (rss=%.1f MB)",
                   fmt, (long)(pageIndex + 1), durationMs, rssMB]
           fields:@{
               @"format": fmt,
               @"page": @(pageIndex),
               @"rss_mb": @(rssMB)
           }];
}

+ (void)recordOPDSOperation:(NSString *)operation
                  urlString:(nullable NSString *)urlString
                 statusCode:(NSInteger)statusCode
                 durationMs:(double)durationMs
              bytesReceived:(int64_t)bytesReceived
                 entryCount:(NSInteger)entryCount
                 reusedConn:(BOOL)reusedConn
                 tlsResumed:(BOOL)tlsResumed
                      error:(nullable NSError *)error {
    K93TelemetryRecorder *rec = [self recorder];
    NSString *op = operation.length > 0 ? operation : @"fetch";
    NSString *safeURL = [self sanitizedURLSummary:urlString];
    NSURL *u = urlString.length > 0 ? [NSURL URLWithString:urlString] : nil;
    NSString *host = u.host.lowercaseString ?: @"";
    uint16_t port = u.port ? (uint16_t)[u.port unsignedShortValue]
                           : ([u.scheme.lowercaseString isEqualToString:@"https"] ? 443 : 80);

    if (durationMs >= 0.0) {
        [rec recordMetric:K93_TELEMETRY_METRIC_RTT_MS value:durationMs];
    }

    BOOL failed = (error != nil || (statusCode > 0 && (statusCode < 200 || statusCode >= 400)));
    int32_t errCode = error ? (int32_t)error.code : (failed ? (int32_t)statusCode : 0);
    NSString *detail = error
        ? (error.localizedDescription ?: @"OPDS request failed")
        : [NSString stringWithFormat:@"OPDS %@ HTTP %ld (%ld entries, reused=%d, resumed=%d)",
           op, (long)statusCode, (long)entryCount, reusedConn ? 1 : 0, tlsResumed ? 1 : 0];

    [rec recordNetworkStage:op
                  subsystem:@"opds"
                       host:host
                       port:port
                 durationMs:durationMs
                  errorCode:errCode
                   sysErrno:0
                     detail:detail
                     fields:@{
                         @"url": safeURL,
                         @"status": @(statusCode),
                         @"bytes": @(bytesReceived),
                         @"entries": @(entryCount),
                         @"reused_conn": @(reusedConn),
                         @"tls_resumed": @(tlsResumed)
                     }];
}

+ (void)recordKoSyncOperation:(NSString *)operation
                    serverURL:(nullable NSString *)serverURL
                   statusCode:(NSInteger)statusCode
                   durationMs:(double)durationMs
                      success:(BOOL)success
                       detail:(nullable NSString *)detail {
    K93TelemetryRecorder *rec = [self recorder];
    NSString *op = operation.length > 0 ? operation : @"sync";
    NSString *safeURL = [self sanitizedURLSummary:serverURL];
    K93TelemetryLevel level = success ? K93_TELEMETRY_LEVEL_INFO : K93_TELEMETRY_LEVEL_ERROR;
    int32_t errCode = success ? 0 : (statusCode > 0 ? (int32_t)statusCode : -1);

    [rec logLevel:level
         category:K93_TELEMETRY_CAT_PROTOCOL
        subsystem:@"kosync"
            event:op
        errorCode:errCode
         sysErrno:0
       durationMs:durationMs
          message:(detail.length > 0 ? detail : (success ? @"KOReader sync OK" : @"KOReader sync failed"))
           fields:@{
               @"server": safeURL,
               @"status": @(statusCode),
               @"ok": @(success)
           }];
}

+ (void)recordWebServerRequestMethod:(NSString *)method
                                path:(NSString *)path
                          statusCode:(NSInteger)statusCode
                          durationMs:(double)durationMs {
    /* Avoid noisy self-logging on telemetry inspection pulls unless error status */
    if ([path hasPrefix:@"/api/telemetry/"] && statusCode >= 200 && statusCode < 400) {
        return;
    }
    K93TelemetryRecorder *rec = [self recorder];
    NSString *safeMethod = method.length > 0 ? method : @"GET";
    NSString *safePath = k93_reader_truncate(path, 128);
    K93TelemetryLevel level = (statusCode >= 500) ? K93_TELEMETRY_LEVEL_ERROR
                            : (statusCode >= 400) ? K93_TELEMETRY_LEVEL_WARN
                                                  : K93_TELEMETRY_LEVEL_INFO;
    int32_t errCode = (statusCode >= 400) ? (int32_t)statusCode : 0;

    [rec logLevel:level
         category:K93_TELEMETRY_CAT_NETWORK
        subsystem:@"webserver"
            event:@"http_request"
        errorCode:errCode
         sysErrno:0
       durationMs:durationMs
          message:[NSString stringWithFormat:@"%@ %@ -> %ld (%.1f ms)",
                   safeMethod, safePath, (long)statusCode, durationMs]
           fields:@{
               @"method": safeMethod,
               @"path": safePath,
               @"status": @(statusCode)
           }];
}

+ (void)recordMemoryPressureTier:(NSInteger)tier
                 currentRSSBytes:(uint64_t)currentRSSBytes
                    peakRSSBytes:(uint64_t)peakRSSBytes
                     budgetBytes:(uint64_t)budgetBytes {
    [[self recorder] recordMemoryPressureTier:tier
                              currentRSSBytes:currentRSSBytes
                                 peakRSSBytes:peakRSSBytes
                                  budgetBytes:budgetBytes];
}

@end
