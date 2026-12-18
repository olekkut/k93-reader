#import <Foundation/Foundation.h>
#import "runtime/K93TelemetryRecorder.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * K93ReaderTelemetry
 * App-level flight recorder facade wiring K93ApplianceKit v2.0.0's
 * K93TelemetryRecorder + K93TelemetryCore into K93Reader v1.1.0.
 *
 * Persists rotating JSONL session logs under:
 *   /var/mobile/Documents/K93Reader/K93Telemetry/session_<YYYYMMDD_HHMMSS>.jsonl
 * with strict automatic secret redaction (zero OPDS passwords, Authorization
 * headers, KOReader sync keys, or PINs ever written to disk).
 */
@interface K93ReaderTelemetry : NSObject

+ (K93TelemetryRecorder *)recorder;

/* Initializes the shared K93Reader v1.1.0 flight recorder, crash breadcrumbs,
 * lifecycle/memory hooks, and K93NetClient Keep-Alive/TLS stage telemetry. */
+ (void)startFlightRecorder;
+ (void)startFlightRecorderWithBaseDirectory:(nullable NSString *)baseDirectory;

+ (void)flush;
+ (void)endSessionWithReason:(nullable NSString *)reason;

/* Registers a transient secret literal so it is scrubbed from all future log strings. */
+ (void)registerSensitiveValue:(nullable NSString *)secret;

/* Strips userinfo (user:pass@) and query parameters from any URL before logging. */
+ (NSString *)sanitizedURLSummary:(nullable NSString *)urlString;

/* Book open, pagination/layout, and page render instrumentation. */
+ (void)recordBookOpenFormat:(NSString *)formatName
                       title:(nullable NSString *)title
               fileSizeBytes:(int64_t)fileSizeBytes
                   pageCount:(NSInteger)pageCount
                  durationMs:(double)durationMs
                    cacheHit:(BOOL)cacheHit
                       error:(nullable NSError *)error;

+ (void)recordBookLayoutFormat:(NSString *)formatName
                    totalPages:(NSInteger)totalPages
                      chapters:(NSInteger)chapters
                    durationMs:(double)durationMs
                      cacheHit:(BOOL)cacheHit;

+ (void)recordPageRenderFormat:(NSString *)formatName
                     pageIndex:(NSInteger)pageIndex
                    durationMs:(double)durationMs;

/* Discover / OPDS fetch, search, download, TLS, and HTTP timing/error instrumentation. */
+ (void)recordOPDSOperation:(NSString *)operation
                  urlString:(nullable NSString *)urlString
                 statusCode:(NSInteger)statusCode
                 durationMs:(double)durationMs
              bytesReceived:(int64_t)bytesReceived
                 entryCount:(NSInteger)entryCount
                 reusedConn:(BOOL)reusedConn
                 tlsResumed:(BOOL)tlsResumed
                      error:(nullable NSError *)error;

/* KOReader sync (remote client & local server) event instrumentation. */
+ (void)recordKoSyncOperation:(NSString *)operation
                    serverURL:(nullable NSString *)serverURL
                   statusCode:(NSInteger)statusCode
                   durationMs:(double)durationMs
                      success:(BOOL)success
                       detail:(nullable NSString *)detail;

/* K93 Web Server HTTP request instrumentation. */
+ (void)recordWebServerRequestMethod:(NSString *)method
                                path:(NSString *)path
                          statusCode:(NSInteger)statusCode
                          durationMs:(double)durationMs;

/* Memory pressure instrumentation (Mach RSS + Peak RSS). */
+ (void)recordMemoryPressureTier:(NSInteger)tier
                 currentRSSBytes:(uint64_t)currentRSSBytes
                    peakRSSBytes:(uint64_t)peakRSSBytes
                     budgetBytes:(uint64_t)budgetBytes;

@end

NS_ASSUME_NONNULL_END
