#import "K93HTTPClient.h"

#include <sys/socket.h>
#include <sys/time.h>
#include <stdlib.h>
#include <string.h>

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
#include <psa/crypto.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/error.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/ssl.h>
#include <mbedtls/version.h>
#include <mbedtls/x509_crt.h>
#include "K93CABundle.h"
#endif

static NSString * const kK93HTTPErrorDomain = @"org.olekkut.k93reader.http";
static NSString * const kK93UserAgent = @"K93Reader/0.4.0 (iPad; iOS 8.4.1)";
static const NSInteger kK93MaxRedirects = 5;

@implementation K93HTTPResponse
@end

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS

#pragma mark - Shared Mozilla Root CA Chain (Parsed Once Cert-by-Cert)

static mbedtls_x509_crt g_k93_shared_cacert;
static int g_k93_ca_loaded_count = 0;
static int g_k93_ca_skipped_count = 0;
static psa_status_t g_k93_psa_status = PSA_ERROR_GENERIC_ERROR;

static mbedtls_x509_crt *k93_get_shared_ca_chain(int *outLoaded, int *outSkipped, psa_status_t *outPSA) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        g_k93_psa_status = psa_crypto_init();
        mbedtls_x509_crt_init(&g_k93_shared_cacert);
        int loaded = 0;
        int skipped = 0;
        for (size_t i = 0; i < k93_mozilla_ca_cert_count; i++) {
            const char *pem = k93_mozilla_ca_certs[i];
            if (!pem || pem[0] == '\0') {
                skipped++;
                continue;
            }
            int ret = mbedtls_x509_crt_parse(&g_k93_shared_cacert,
                                             (const unsigned char *)pem,
                                             strlen(pem) + 1);
            if (ret == 0) {
                loaded++;
            } else {
                skipped++;
            }
        }
        g_k93_ca_loaded_count = loaded;
        g_k93_ca_skipped_count = skipped;
    });
    if (outLoaded) *outLoaded = g_k93_ca_loaded_count;
    if (outSkipped) *outSkipped = g_k93_ca_skipped_count;
    if (outPSA) *outPSA = g_k93_psa_status;
    return &g_k93_shared_cacert;
}

#pragma mark - Streaming HTTP/1.1 Chunked Transfer Decoder

typedef enum {
    K93ChunkStateSizeLine = 0,
    K93ChunkStateData     = 1,
    K93ChunkStateCRLF     = 2,
    K93ChunkStateDone     = 3
} K93ChunkState;

typedef struct {
    K93ChunkState state;
    size_t remaining;
    char size_line[64];
    size_t size_line_len;
    int crlf_seen;
} K93ChunkDecoder;

static void k93_chunk_decoder_init(K93ChunkDecoder *dec) {
    memset(dec, 0, sizeof(*dec));
    dec->state = K93ChunkStateSizeLine;
}

static void k93_emit_body_bytes(const uint8_t *ptr,
                                size_t len,
                                FILE *outFP,
                                NSMutableData *bodyAcc,
                                int64_t *receivedBody) {
    if (len == 0) return;
    if (outFP) {
        fwrite(ptr, 1, len, outFP);
    } else if (bodyAcc) {
        [bodyAcc appendBytes:ptr length:len];
    }
    if (receivedBody) {
        *receivedBody += (int64_t)len;
    }
}

static void k93_chunk_decoder_feed(K93ChunkDecoder *dec,
                                   const uint8_t *buf,
                                   size_t len,
                                   FILE *outFP,
                                   NSMutableData *bodyAcc,
                                   int64_t *receivedBody) {
    size_t pos = 0;
    while (pos < len && dec->state != K93ChunkStateDone) {
        if (dec->state == K93ChunkStateSizeLine) {
            uint8_t ch = buf[pos++];
            if (ch == '\n') {
                while (dec->size_line_len > 0 &&
                       (dec->size_line[dec->size_line_len - 1] == '\r' ||
                        dec->size_line[dec->size_line_len - 1] == ' ' ||
                        dec->size_line[dec->size_line_len - 1] == '\t')) {
                    dec->size_line_len--;
                }
                dec->size_line[dec->size_line_len] = '\0';
                if (dec->size_line_len == 0) {
                    continue;
                }
                char *semi = strchr(dec->size_line, ';');
                if (semi) *semi = '\0';
                unsigned long sz = strtoul(dec->size_line, NULL, 16);
                dec->size_line_len = 0;
                if (sz == 0) {
                    dec->state = K93ChunkStateDone;
                } else {
                    dec->remaining = (size_t)sz;
                    dec->state = K93ChunkStateData;
                }
            } else if (dec->size_line_len + 1 < sizeof(dec->size_line)) {
                dec->size_line[dec->size_line_len++] = (char)ch;
            }
        } else if (dec->state == K93ChunkStateData) {
            size_t avail = len - pos;
            size_t take = avail < dec->remaining ? avail : dec->remaining;
            k93_emit_body_bytes(buf + pos, take, outFP, bodyAcc, receivedBody);
            pos += take;
            dec->remaining -= take;
            if (dec->remaining == 0) {
                dec->crlf_seen = 0;
                dec->state = K93ChunkStateCRLF;
            }
        } else if (dec->state == K93ChunkStateCRLF) {
            uint8_t ch = buf[pos++];
            if (ch == '\n') {
                dec->state = K93ChunkStateSizeLine;
                dec->size_line_len = 0;
            } else if (ch == '\r') {
                dec->crlf_seen = 1;
            } else {
                dec->state = K93ChunkStateSizeLine;
                dec->size_line_len = 0;
                if (dec->size_line_len + 1 < sizeof(dec->size_line)) {
                    dec->size_line[dec->size_line_len++] = (char)ch;
                }
            }
        }
    }
}

#endif

#pragma mark - Header Helpers

static NSDictionary<NSString *, NSString *> *k93_mergeAuthHeaders(
    NSDictionary<NSString *, NSString *> * _Nullable headers,
    NSString * _Nullable username,
    NSString * _Nullable password) {
    NSString *authVal = [K93HTTPClient basicAuthHeaderForUsername:username password:password];
    if (authVal.length == 0) {
        return headers ?: @{};
    }
    NSMutableDictionary<NSString *, NSString *> *merged =
        headers ? [headers mutableCopy] : [NSMutableDictionary dictionary];
    BOOL hasAuth = NO;
    for (NSString *k in merged) {
        if ([k.lowercaseString isEqualToString:@"authorization"]) {
            hasAuth = YES;
            break;
        }
    }
    if (!hasAuth) {
        merged[@"Authorization"] = authVal;
    }
    return merged;
}

static NSDictionary<NSString *, NSString *> *k93_stripAuthHeaders(
    NSDictionary<NSString *, NSString *> * _Nullable headers) {
    if (!headers || headers.count == 0) return @{};
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionaryWithCapacity:headers.count];
    for (NSString *k in headers) {
        if (![k.lowercaseString isEqualToString:@"authorization"]) {
            out[k] = headers[k];
        }
    }
    return out;
}

static BOOL k93_isRedirectStatus(NSInteger statusCode) {
    return (statusCode == 301 || statusCode == 302 || statusCode == 303 ||
            statusCode == 307 || statusCode == 308);
}

#pragma mark - Download Delegate Helper (NSURLSession streaming to disk)

@interface K93SessionDownloadHelper : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, copy) NSString *destPath;
@property (nonatomic, copy) NSString *tempPath;
@property (nonatomic, strong, nullable) NSFileHandle *fileHandle;
@property (nonatomic, assign) int64_t bytesReceived;
@property (nonatomic, assign) int64_t expectedBytes;
@property (nonatomic, assign) NSInteger statusCode;
@property (nonatomic, copy, nullable) K93HTTPProgressBlock progressBlock;
@property (nonatomic, copy) K93HTTPDownloadCompletionBlock completionBlock;
@property (nonatomic, strong, nullable) NSError *writeError;
@end

@implementation K93SessionDownloadHelper

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    (void)session;
    (void)dataTask;
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        self.statusCode = [(NSHTTPURLResponse *)response statusCode];
    } else {
        self.statusCode = 200;
    }
    self.expectedBytes = response.expectedContentLength;
    if (self.statusCode >= 200 && self.statusCode < 300) {
        [[NSFileManager defaultManager] createFileAtPath:self.tempPath contents:nil attributes:nil];
        self.fileHandle = [NSFileHandle fileHandleForWritingAtPath:self.tempPath];
        if (!self.fileHandle) {
            self.writeError = [NSError errorWithDomain:kK93HTTPErrorDomain
                                                  code:-10
                                              userInfo:@{NSLocalizedDescriptionKey: @"Failed to open destination file"}];
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
        completionHandler(NSURLSessionResponseAllow);
    } else {
        completionHandler(NSURLSessionResponseCancel);
    }
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    (void)session;
    (void)dataTask;
    if (!self.fileHandle || self.writeError) return;
    @try {
        [self.fileHandle writeData:data];
        self.bytesReceived += (int64_t)data.length;
        K93HTTPProgressBlock pb = self.progressBlock;
        if (pb) {
            int64_t rx = self.bytesReceived;
            int64_t ex = self.expectedBytes;
            dispatch_async(dispatch_get_main_queue(), ^{
                pb(rx, ex);
            });
        }
    } @catch (NSException *ex) {
        self.writeError = [NSError errorWithDomain:kK93HTTPErrorDomain
                                              code:-11
                                          userInfo:@{NSLocalizedDescriptionKey: ex.reason ?: @"Disk write error"}];
    }
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    (void)task;
    [self.fileHandle closeFile];
    self.fileHandle = nil;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *finalErr = self.writeError ?: error;
    BOOL ok = NO;

    if (!finalErr && self.statusCode >= 200 && self.statusCode < 300) {
        [fm removeItemAtPath:self.destPath error:nil];
        NSError *mvErr = nil;
        if ([fm moveItemAtPath:self.tempPath toPath:self.destPath error:&mvErr]) {
            ok = YES;
        } else {
            finalErr = mvErr;
        }
    }

    if (!ok) {
        [fm removeItemAtPath:self.tempPath error:nil];
        if (!finalErr) {
            finalErr = [NSError errorWithDomain:kK93HTTPErrorDomain
                                           code:self.statusCode
                                       userInfo:@{NSLocalizedDescriptionKey:
                                                      [NSString stringWithFormat:@"HTTP status %ld", (long)self.statusCode]}];
        }
    }

    [session finishTasksAndInvalidate];
    K93HTTPDownloadCompletionBlock cb = self.completionBlock;
    NSInteger code = self.statusCode;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (cb) cb(ok, code, finalErr);
    });
}

@end

#pragma mark - K93HTTPClient

@interface K93HTTPClient ()
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) dispatch_queue_t tlsQueue;
@end

@implementation K93HTTPClient

+ (instancetype)sharedClient {
    static K93HTTPClient *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93HTTPClient alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 20.0;
        cfg.timeoutIntervalForResource = 180.0;
        cfg.URLCache = nil;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        _session = [NSURLSession sessionWithConfiguration:cfg];
        _tlsQueue = dispatch_queue_create("org.olekkut.k93reader.http.tls", DISPATCH_QUEUE_CONCURRENT);
    }
    return self;
}

+ (BOOL)hasEmbeddedTLS {
#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    return YES;
#else
    return NO;
#endif
}

+ (NSInteger)loadedRootCACount {
#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    int loaded = 0;
    (void)k93_get_shared_ca_chain(&loaded, NULL, NULL);
    return (NSInteger)loaded;
#else
    return 0;
#endif
}

+ (NSString *)tlsBackendDescription {
#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    char ver[32] = {0};
    mbedtls_version_get_string(ver);
    NSInteger caCount = [self loadedRootCACount];
    return [NSString stringWithFormat:@"mbedTLS %s (embedded TLS 1.2/1.3 + %ld Mozilla Root CAs)",
            ver, (long)caCount];
#else
    return @"NSURLSession (iOS 8 system TLS; LAN HTTP + compatible HTTPS)";
#endif
}

+ (nullable NSString *)basicAuthHeaderForUsername:(nullable NSString *)username
                                         password:(nullable NSString *)password {
    if (username.length == 0 && password.length == 0) {
        return nil;
    }
    NSString *raw = [NSString stringWithFormat:@"%@:%@", username ?: @"", password ?: @""];
    NSData *rawData = [raw dataUsingEncoding:NSUTF8StringEncoding];
    if (rawData.length == 0) {
        return nil;
    }
    NSString *encoded = [rawData base64EncodedStringWithOptions:0];
    return [NSString stringWithFormat:@"Basic %@", encoded];
}

+ (BOOL)verifyEmbeddedTLSContext:(NSString **)outDetails {
#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    int caLoaded = 0;
    int caSkipped = 0;
    psa_status_t psaStatus = PSA_ERROR_GENERIC_ERROR;
    mbedtls_x509_crt *cacert = k93_get_shared_ca_chain(&caLoaded, &caSkipped, &psaStatus);
    if (psaStatus != PSA_SUCCESS) {
        if (outDetails) *outDetails = [NSString stringWithFormat:@"psa_crypto_init failed (%d)", (int)psaStatus];
        return NO;
    }

    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context ctr_drbg;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config conf;

    mbedtls_entropy_init(&entropy);
    mbedtls_ctr_drbg_init(&ctr_drbg);
    mbedtls_ssl_init(&ssl);
    mbedtls_ssl_config_init(&conf);

    const char *pers = "k93reader_selftest";
    int drbgRet = mbedtls_ctr_drbg_seed(&ctr_drbg, mbedtls_entropy_func, &entropy,
                                        (const unsigned char *)pers, strlen(pers));
    int cfgRet = mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT,
                                             MBEDTLS_SSL_TRANSPORT_STREAM,
                                             MBEDTLS_SSL_PRESET_DEFAULT);
    mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
    mbedtls_ssl_conf_ca_chain(&conf, cacert, NULL);
    mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &ctr_drbg);
    int sslRet = (cfgRet == 0) ? mbedtls_ssl_setup(&ssl, &conf) : cfgRet;

    char ver[32] = {0};
    mbedtls_version_get_string(ver);

    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&conf);
    mbedtls_ctr_drbg_free(&ctr_drbg);
    mbedtls_entropy_free(&entropy);

    BOOL ok = (drbgRet == 0 && caLoaded >= 100 && sslRet == 0);
    if (outDetails) {
        *outDetails = [NSString stringWithFormat:@"Mbed TLS %s drbg=%d ca_loaded=%d ca_skipped=%d ssl_setup=%d",
                       ver, drbgRet, caLoaded, caSkipped, sslRet];
    }
    return ok;
#else
    if (outDetails) *outDetails = [self tlsBackendDescription];
    return YES;
#endif
}

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
/* Embedded mbedTLS HTTPS client for modern TLS 1.2/1.3 servers on iOS 8.4.1. */
- (void)performMbedTLSRequest:(NSString *)initialMethod
                          url:(NSURL *)initialURL
                      headers:(nullable NSDictionary<NSString *, NSString *> *)initialHeaders
                         body:(nullable NSData *)initialBody
                     destPath:(nullable NSString *)destPath
                     progress:(nullable K93HTTPProgressBlock)progress
                   completion:(void (^)(K93HTTPResponse *resp))completion {
    dispatch_async(self.tlsQueue, ^{
        @autoreleasepool {
            int caLoaded = 0;
            psa_status_t psaStatus = PSA_ERROR_GENERIC_ERROR;
            mbedtls_x509_crt *cacert = k93_get_shared_ca_chain(&caLoaded, NULL, &psaStatus);

            K93HTTPResponse *resp = [[K93HTTPResponse alloc] init];
            if (psaStatus != PSA_SUCCESS || caLoaded == 0) {
                resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain
                                                 code:-20
                                             userInfo:@{NSLocalizedDescriptionKey: @"mbedTLS crypto/CA initialization failed"}];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(resp);
                });
                return;
            }

            NSURL *currentURL = initialURL;
            NSString *currentMethod = initialMethod ?: @"GET";
            NSDictionary<NSString *, NSString *> *currentHeaders = initialHeaders ?: @{};
            NSData *currentBody = initialBody;

            for (NSInteger hop = 0; hop <= kK93MaxRedirects; hop++) {
                resp = [[K93HTTPResponse alloc] init];
                resp.finalURLString = currentURL.absoluteString;

                /* If a redirect downgraded to plain HTTP, hand off to NSURLSession cleanly. */
                if (![currentURL.scheme.lowercaseString isEqualToString:@"https"]) {
                    if (destPath.length > 0) {
                        [self downloadURLString:currentURL.absoluteString
                                     toFilePath:destPath
                                        headers:currentHeaders
                                       progress:progress
                                     completion:^(BOOL success, NSInteger statusCode, NSError * _Nullable error) {
                            K93HTTPResponse *handoff = [[K93HTTPResponse alloc] init];
                            handoff.statusCode = statusCode;
                            handoff.error = success ? nil : error;
                            handoff.finalURLString = currentURL.absoluteString;
                            if (completion) completion(handoff);
                        }];
                    } else {
                        [self requestWithMethod:currentMethod
                                      urlString:currentURL.absoluteString
                                        headers:currentHeaders
                                           body:currentBody
                                     completion:completion];
                    }
                    return;
                }

                NSString *host = currentURL.host ?: @"";
                NSString *portStr = currentURL.port ? [currentURL.port stringValue] : @"443";
                NSString *path = currentURL.path.length > 0 ? currentURL.path : @"/";
                /* Preserve trailing slash if present in resourceSpecifier */
                NSString *absStr = currentURL.absoluteString ?: @"";
                NSRange schemeRange = [absStr rangeOfString:@"://"];
                if (schemeRange.location != NSNotFound) {
                    NSUInteger afterScheme = NSMaxRange(schemeRange);
                    NSRange slashRange = [absStr rangeOfString:@"/"
                                                       options:0
                                                         range:NSMakeRange(afterScheme, absStr.length - afterScheme)];
                    if (slashRange.location != NSNotFound) {
                        NSString *rawPathAndQuery = [absStr substringFromIndex:slashRange.location];
                        NSRange hashRange = [rawPathAndQuery rangeOfString:@"#"];
                        if (hashRange.location != NSNotFound) {
                            rawPathAndQuery = [rawPathAndQuery substringToIndex:hashRange.location];
                        }
                        if (rawPathAndQuery.length > 0) {
                            path = rawPathAndQuery;
                        }
                    }
                }

                mbedtls_net_context server_fd;
                mbedtls_entropy_context entropy;
                mbedtls_ctr_drbg_context ctr_drbg;
                mbedtls_ssl_context ssl;
                mbedtls_ssl_config conf;

                mbedtls_net_init(&server_fd);
                mbedtls_ssl_init(&ssl);
                mbedtls_ssl_config_init(&conf);
                mbedtls_ctr_drbg_init(&ctr_drbg);
                mbedtls_entropy_init(&entropy);

                BOOL shouldFollowRedirect = NO;
                NSURL *nextRedirectURL = nil;

                const char *pers = "k93reader_tls";
                int ret = mbedtls_ctr_drbg_seed(&ctr_drbg, mbedtls_entropy_func, &entropy,
                                                (const unsigned char *)pers, strlen(pers));
                if (ret != 0) {
                    resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                 userInfo:@{NSLocalizedDescriptionKey: @"mbedTLS DRBG init failed"}];
                    goto hop_cleanup;
                }

                ret = mbedtls_net_connect(&server_fd, host.UTF8String, portStr.UTF8String, MBEDTLS_NET_PROTO_TCP);
                if (ret != 0) {
                    resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                 userInfo:@{NSLocalizedDescriptionKey:
                                                                [NSString stringWithFormat:@"TCP connect failed for %@", host]}];
                    goto hop_cleanup;
                }

                {
                    struct timeval tv;
                    tv.tv_sec = 20;
                    tv.tv_usec = 0;
                    (void)setsockopt(server_fd.fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
                    (void)setsockopt(server_fd.fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
                }

                ret = mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT,
                                                  MBEDTLS_SSL_TRANSPORT_STREAM,
                                                  MBEDTLS_SSL_PRESET_DEFAULT);
                if (ret != 0) {
                    resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                 userInfo:@{NSLocalizedDescriptionKey: @"mbedTLS config failed"}];
                    goto hop_cleanup;
                }

                mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
                mbedtls_ssl_conf_ca_chain(&conf, cacert, NULL);
                mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &ctr_drbg);

                ret = mbedtls_ssl_setup(&ssl, &conf);
                if (ret == 0) {
                    ret = mbedtls_ssl_set_hostname(&ssl, host.UTF8String);
                }
                if (ret != 0) {
                    resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                 userInfo:@{NSLocalizedDescriptionKey: @"mbedTLS setup failed"}];
                    goto hop_cleanup;
                }

                mbedtls_ssl_set_bio(&ssl, &server_fd, mbedtls_net_send, mbedtls_net_recv, NULL);

                while ((ret = mbedtls_ssl_handshake(&ssl)) != 0) {
                    if (ret != MBEDTLS_ERR_SSL_WANT_READ && ret != MBEDTLS_ERR_SSL_WANT_WRITE) {
                        char errbuf[128] = {0};
                        mbedtls_strerror(ret, errbuf, sizeof(errbuf));
                        uint32_t vflags = mbedtls_ssl_get_verify_result(&ssl);
                        NSString *msg = [NSString stringWithFormat:@"TLS handshake failed: %s (verify=0x%x)",
                                         errbuf, (unsigned int)vflags];
                        resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                     userInfo:@{NSLocalizedDescriptionKey: msg}];
                        goto hop_cleanup;
                    }
                }

                {
                    NSString *hostHeader = currentURL.port
                        ? [NSString stringWithFormat:@"%@:%@", host, currentURL.port]
                        : host;
                    NSMutableString *reqHdr = [NSMutableString stringWithFormat:
                        @"%@ %@ HTTP/1.1\r\nHost: %@\r\nUser-Agent: %@\r\nAccept-Encoding: identity\r\nConnection: close\r\n",
                        currentMethod, path, hostHeader, kK93UserAgent];

                    for (NSString *k in currentHeaders) {
                        NSString *kl = k.lowercaseString;
                        if ([kl isEqualToString:@"host"] ||
                            [kl isEqualToString:@"connection"] ||
                            [kl isEqualToString:@"accept-encoding"]) {
                            continue;
                        }
                        [reqHdr appendFormat:@"%@: %@\r\n", k, currentHeaders[k]];
                    }
                    if (currentBody.length > 0) {
                        [reqHdr appendFormat:@"Content-Length: %lu\r\n", (unsigned long)currentBody.length];
                    }
                    [reqHdr appendString:@"\r\n"];

                    NSMutableData *wire = [[reqHdr dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
                    if (currentBody.length > 0) {
                        [wire appendData:currentBody];
                    }

                    const unsigned char *wptr = (const unsigned char *)wire.bytes;
                    size_t wrem = wire.length;
                    while (wrem > 0) {
                        ret = mbedtls_ssl_write(&ssl, wptr, wrem);
                        if (ret > 0) {
                            wptr += ret;
                            wrem -= (size_t)ret;
                        } else if (ret != MBEDTLS_ERR_SSL_WANT_READ && ret != MBEDTLS_ERR_SSL_WANT_WRITE) {
                            resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                         userInfo:@{NSLocalizedDescriptionKey: @"TLS write failed"}];
                            goto hop_cleanup;
                        }
                    }

                    NSMutableData *headerAcc = [NSMutableData data];
                    NSMutableData *bodyAcc = destPath ? nil : [NSMutableData data];
                    FILE *outFP = NULL;
                    NSString *tmpPath = destPath ? [destPath stringByAppendingString:@".k93dl"] : nil;
                    BOOL headersParsed = NO;
                    BOOL isChunked = NO;
                    K93ChunkDecoder chunkDec;
                    k93_chunk_decoder_init(&chunkDec);
                    int64_t expectedLen = -1;
                    int64_t receivedBody = 0;

                    unsigned char rbuf[16384];
                    for (;;) {
                        ret = mbedtls_ssl_read(&ssl, rbuf, sizeof(rbuf));
                        if (ret == MBEDTLS_ERR_SSL_WANT_READ ||
                            ret == MBEDTLS_ERR_SSL_WANT_WRITE ||
                            ret == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET) {
                            continue;
                        }
                        if (ret == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY || ret == 0) break;
                        if (ret < 0) {
                            if (!headersParsed) {
                                char errbuf[128] = {0};
                                mbedtls_strerror(ret, errbuf, sizeof(errbuf));
                                resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                             userInfo:@{NSLocalizedDescriptionKey:
                                                                            [NSString stringWithFormat:@"TLS read failed: %s", errbuf]}];
                            }
                            break;
                        }

                        const uint8_t *chunkPtr = (const uint8_t *)rbuf;
                        size_t chunkLen = (size_t)ret;

                        if (!headersParsed) {
                            [headerAcc appendBytes:chunkPtr length:chunkLen];
                            const uint8_t *hb = (const uint8_t *)headerAcc.bytes;
                            NSUInteger hl = headerAcc.length;
                            for (NSUInteger i = 0; i + 3 < hl; i++) {
                                if (hb[i] == '\r' && hb[i + 1] == '\n' && hb[i + 2] == '\r' && hb[i + 3] == '\n') {
                                    NSString *hStr = [[NSString alloc] initWithBytes:hb length:i encoding:NSISOLatin1StringEncoding];
                                    NSArray<NSString *> *hLines = [hStr componentsSeparatedByString:@"\r\n"];
                                    if (hLines.count > 0) {
                                        NSArray<NSString *> *parts = [hLines[0] componentsSeparatedByString:@" "];
                                        if (parts.count >= 2) {
                                            resp.statusCode = [parts[1] integerValue];
                                        }
                                    }
                                    NSMutableDictionary<NSString *, NSString *> *hDict = [NSMutableDictionary dictionary];
                                    for (NSUInteger li = 1; li < hLines.count; li++) {
                                        NSRange c = [hLines[li] rangeOfString:@":"];
                                        if (c.location != NSNotFound) {
                                            NSString *k = [[hLines[li] substringToIndex:c.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
                                            NSString *v = [[hLines[li] substringFromIndex:c.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                                            hDict[k] = v;
                                        }
                                    }
                                    resp.headers = hDict;
                                    if (hDict[@"content-length"]) {
                                        expectedLen = [hDict[@"content-length"] longLongValue];
                                    }
                                    NSString *te = hDict[@"transfer-encoding"].lowercaseString;
                                    if (te && [te rangeOfString:@"chunked"].location != NSNotFound) {
                                        isChunked = YES;
                                    }
                                    headersParsed = YES;

                                    if (k93_isRedirectStatus(resp.statusCode) &&
                                        hDict[@"location"].length > 0 &&
                                        hop < kK93MaxRedirects) {
                                        NSURL *resolved = [NSURL URLWithString:hDict[@"location"] relativeToURL:currentURL];
                                        if (resolved.absoluteURL) {
                                            nextRedirectURL = resolved.absoluteURL;
                                            shouldFollowRedirect = YES;
                                        }
                                        break;
                                    }

                                    if (tmpPath && resp.statusCode >= 200 && resp.statusCode < 300) {
                                        outFP = fopen(tmpPath.UTF8String, "wb");
                                        if (!outFP) {
                                            resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain
                                                                             code:-10
                                                                         userInfo:@{NSLocalizedDescriptionKey: @"Failed to open destination file"}];
                                            break;
                                        }
                                    }
                                    NSUInteger bodyStart = i + 4;
                                    if (bodyStart < hl) {
                                        const uint8_t *remPtr = hb + bodyStart;
                                        size_t remLen = hl - bodyStart;
                                        if (isChunked) {
                                            k93_chunk_decoder_feed(&chunkDec, remPtr, remLen, outFP, bodyAcc, &receivedBody);
                                        } else {
                                            k93_emit_body_bytes(remPtr, remLen, outFP, bodyAcc, &receivedBody);
                                        }
                                    }
                                    break;
                                }
                            }
                            if (shouldFollowRedirect || resp.error) {
                                break;
                            }
                        } else {
                            if (isChunked) {
                                k93_chunk_decoder_feed(&chunkDec, chunkPtr, chunkLen, outFP, bodyAcc, &receivedBody);
                            } else {
                                k93_emit_body_bytes(chunkPtr, chunkLen, outFP, bodyAcc, &receivedBody);
                            }
                            if (progress) {
                                int64_t rx = receivedBody;
                                int64_t ex = expectedLen;
                                dispatch_async(dispatch_get_main_queue(), ^{
                                    progress(rx, ex);
                                });
                            }
                            if (isChunked && chunkDec.state == K93ChunkStateDone) {
                                break;
                            }
                        }
                    }

                    if (outFP) {
                        fclose(outFP);
                        if (!resp.error && resp.statusCode >= 200 && resp.statusCode < 300) {
                            [[NSFileManager defaultManager] removeItemAtPath:destPath error:nil];
                            [[NSFileManager defaultManager] moveItemAtPath:tmpPath toPath:destPath error:nil];
                        } else {
                            [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
                        }
                    }
                    resp.body = bodyAcc;
                }

                mbedtls_ssl_close_notify(&ssl);

            hop_cleanup:
                mbedtls_net_free(&server_fd);
                mbedtls_ssl_free(&ssl);
                mbedtls_ssl_config_free(&conf);
                mbedtls_ctr_drbg_free(&ctr_drbg);
                mbedtls_entropy_free(&entropy);

                if (shouldFollowRedirect && nextRedirectURL) {
                    BOOL sameHost = [currentURL.host.lowercaseString isEqualToString:nextRedirectURL.host.lowercaseString];
                    BOOL sameScheme = [currentURL.scheme.lowercaseString isEqualToString:nextRedirectURL.scheme.lowercaseString];
                    if (!sameHost || !sameScheme) {
                        currentHeaders = k93_stripAuthHeaders(currentHeaders);
                    }
                    if (resp.statusCode == 303 ||
                        ((resp.statusCode == 301 || resp.statusCode == 302) &&
                         [currentMethod.uppercaseString isEqualToString:@"POST"])) {
                        currentMethod = @"GET";
                        currentBody = nil;
                    }
                    currentURL = nextRedirectURL;
                    continue;
                }
                break;
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(resp);
            });
        }
    });
}
#endif

- (void)requestWithMethod:(NSString *)method
                urlString:(NSString *)urlString
                  headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                     body:(nullable NSData *)body
               completion:(K93HTTPCompletionBlock)completion {
    [self requestWithMethod:method
                  urlString:urlString
                    headers:headers
                       body:body
                   username:nil
                   password:nil
                 completion:completion];
}

- (void)requestWithMethod:(NSString *)method
                urlString:(NSString *)urlString
                  headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                     body:(nullable NSData *)body
                 username:(nullable NSString *)username
                 password:(nullable NSString *)password
               completion:(K93HTTPCompletionBlock)completion {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        K93HTTPResponse *resp = [[K93HTTPResponse alloc] init];
        resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid URL"}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(resp);
        });
        return;
    }

    NSDictionary<NSString *, NSString *> *effHeaders = k93_mergeAuthHeaders(headers, username, password);

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    if ([url.scheme.lowercaseString isEqualToString:@"https"]) {
        [self performMbedTLSRequest:method
                                url:url
                            headers:effHeaders
                               body:body
                           destPath:nil
                           progress:nil
                         completion:completion];
        return;
    }
#endif

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = method;
    req.HTTPBody = body;
    [req setValue:kK93UserAgent forHTTPHeaderField:@"User-Agent"];
    for (NSString *k in effHeaders) {
        [req setValue:effHeaders[k] forHTTPHeaderField:k];
    }

    NSURLSessionDataTask *task =
        [self.session dataTaskWithRequest:req
                        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        K93HTTPResponse *resp = [[K93HTTPResponse alloc] init];
        resp.body = data;
        resp.error = error;
        resp.finalURLString = response.URL.absoluteString ?: urlString;
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
            resp.statusCode = httpResp.statusCode;
            NSMutableDictionary<NSString *, NSString *> *lower = [NSMutableDictionary dictionary];
            for (id k in httpResp.allHeaderFields) {
                lower[[k description].lowercaseString] = [httpResp.allHeaderFields[k] description];
            }
            resp.headers = lower;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(resp);
        });
    }];
    [task resume];
}

- (void)downloadURLString:(NSString *)urlString
               toFilePath:(NSString *)destPath
                  headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                 progress:(nullable K93HTTPProgressBlock)progress
               completion:(K93HTTPDownloadCompletionBlock)completion {
    [self downloadURLString:urlString
                 toFilePath:destPath
                    headers:headers
                   username:nil
                   password:nil
                   progress:progress
                 completion:completion];
}

- (void)downloadURLString:(NSString *)urlString
               toFilePath:(NSString *)destPath
                  headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                 username:(nullable NSString *)username
                 password:(nullable NSString *)password
                 progress:(nullable K93HTTPProgressBlock)progress
               completion:(K93HTTPDownloadCompletionBlock)completion {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        NSError *err = [NSError errorWithDomain:kK93HTTPErrorDomain
                                           code:-1
                                       userInfo:@{NSLocalizedDescriptionKey: @"Invalid download URL"}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, 0, err);
        });
        return;
    }

    NSDictionary<NSString *, NSString *> *effHeaders = k93_mergeAuthHeaders(headers, username, password);

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    if ([url.scheme.lowercaseString isEqualToString:@"https"]) {
        [self performMbedTLSRequest:@"GET"
                                url:url
                            headers:effHeaders
                               body:nil
                           destPath:destPath
                           progress:progress
                         completion:^(K93HTTPResponse *resp) {
            BOOL ok = (!resp.error && resp.statusCode >= 200 && resp.statusCode < 300);
            NSError *err = resp.error;
            if (!ok && !err) {
                err = [NSError errorWithDomain:kK93HTTPErrorDomain
                                          code:resp.statusCode
                                      userInfo:@{NSLocalizedDescriptionKey:
                                                     [NSString stringWithFormat:@"HTTP status %ld", (long)resp.statusCode]}];
            }
            if (completion) completion(ok, resp.statusCode, err);
        }];
        return;
    }
#endif

    K93SessionDownloadHelper *helper = [[K93SessionDownloadHelper alloc] init];
    helper.destPath = destPath;
    helper.tempPath = [destPath stringByAppendingString:@".k93dl"];
    helper.progressBlock = progress;
    helper.completionBlock = completion;

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    cfg.timeoutIntervalForRequest = 30.0;
    cfg.timeoutIntervalForResource = 300.0;
    NSURLSession *dlSession = [NSURLSession sessionWithConfiguration:cfg delegate:helper delegateQueue:nil];

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:kK93UserAgent forHTTPHeaderField:@"User-Agent"];
    for (NSString *k in effHeaders) {
        [req setValue:effHeaders[k] forHTTPHeaderField:k];
    }

    NSURLSessionDataTask *task = [dlSession dataTaskWithRequest:req];
    [task resume];
}

@end
