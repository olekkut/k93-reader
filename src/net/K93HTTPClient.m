#import "K93HTTPClient.h"

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
#include <psa/crypto.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/error.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/ssl.h>
#include <mbedtls/version.h>
#include <mbedtls/x509_crt.h>
#include "k93_ca_bundle.h"
#endif

static NSString * const kK93HTTPErrorDomain = @"org.olekkut.k93reader.http";

@implementation K93HTTPResponse
@end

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

+ (NSString *)tlsBackendDescription {
#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    char ver[32] = {0};
    mbedtls_version_get_string(ver);
    return [NSString stringWithFormat:@"mbedTLS %s (embedded TLS 1.2/1.3 + 22 Root CAs)", ver];
#else
    return @"NSURLSession (iOS 8 system TLS; LAN HTTP + compatible HTTPS)";
#endif
}

+ (BOOL)verifyEmbeddedTLSContext:(NSString **)outDetails {
#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    static dispatch_once_t psaOnce;
    static psa_status_t psaStatus = PSA_ERROR_GENERIC_ERROR;
    dispatch_once(&psaOnce, ^{
        psaStatus = psa_crypto_init();
    });
    if (psaStatus != PSA_SUCCESS) {
        if (outDetails) *outDetails = [NSString stringWithFormat:@"psa_crypto_init failed (%d)", (int)psaStatus];
        return NO;
    }

    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context ctr_drbg;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config conf;
    mbedtls_x509_crt cacert;

    mbedtls_entropy_init(&entropy);
    mbedtls_ctr_drbg_init(&ctr_drbg);
    mbedtls_ssl_init(&ssl);
    mbedtls_ssl_config_init(&conf);
    mbedtls_x509_crt_init(&cacert);

    const char *pers = "k93reader_selftest";
    int drbgRet = mbedtls_ctr_drbg_seed(&ctr_drbg, mbedtls_entropy_func, &entropy,
                                        (const unsigned char *)pers, strlen(pers));
    int caRet = mbedtls_x509_crt_parse(&cacert, (const unsigned char *)k93_ca_bundle_pem,
                                       k93_ca_bundle_pem_len);
    int caCount = 0;
    for (mbedtls_x509_crt *c = &cacert; c != NULL && c->raw.len > 0; c = c->next) {
        caCount++;
    }
    int cfgRet = mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT,
                                             MBEDTLS_SSL_TRANSPORT_STREAM,
                                             MBEDTLS_SSL_PRESET_DEFAULT);
    mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
    mbedtls_ssl_conf_ca_chain(&conf, &cacert, NULL);
    mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &ctr_drbg);
    int sslRet = (cfgRet == 0) ? mbedtls_ssl_setup(&ssl, &conf) : cfgRet;

    char ver[32] = {0};
    mbedtls_version_get_string(ver);

    mbedtls_x509_crt_free(&cacert);
    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&conf);
    mbedtls_ctr_drbg_free(&ctr_drbg);
    mbedtls_entropy_free(&entropy);

    BOOL ok = (drbgRet == 0 && caRet == 0 && caCount > 0 && sslRet == 0);
    if (outDetails) {
        *outDetails = [NSString stringWithFormat:@"Mbed TLS %s drbg=%d ca_err=%d ca_count=%d ssl_setup=%d",
                       ver, drbgRet, caRet, caCount, sslRet];
    }
    return ok;
#else
    if (outDetails) *outDetails = [self tlsBackendDescription];
    return YES;
#endif
}

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
/* Minimal embedded mbedTLS HTTPS client for modern TLS 1.3 servers on iOS 8.4.1. */
- (void)performMbedTLSRequest:(NSString *)method
                          url:(NSURL *)url
                      headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                         body:(nullable NSData *)body
                     destPath:(nullable NSString *)destPath
                     progress:(nullable K93HTTPProgressBlock)progress
                   completion:(void (^)(K93HTTPResponse *resp))completion {
    dispatch_async(self.tlsQueue, ^{
        @autoreleasepool {
            static dispatch_once_t psaOnce;
            dispatch_once(&psaOnce, ^{
                (void)psa_crypto_init();
            });

            K93HTTPResponse *resp = [[K93HTTPResponse alloc] init];
            NSString *host = url.host ?: @"";
            NSString *portStr = url.port ? [url.port stringValue] : @"443";
            NSString *path = url.path.length > 0 ? url.path : @"/";
            if (url.query.length > 0) {
                path = [NSString stringWithFormat:@"%@?%@", path, url.query];
            }

            mbedtls_net_context server_fd;
            mbedtls_entropy_context entropy;
            mbedtls_ctr_drbg_context ctr_drbg;
            mbedtls_ssl_context ssl;
            mbedtls_ssl_config conf;
            mbedtls_x509_crt cacert;

            mbedtls_net_init(&server_fd);
            mbedtls_ssl_init(&ssl);
            mbedtls_ssl_config_init(&conf);
            mbedtls_x509_crt_init(&cacert);
            mbedtls_ctr_drbg_init(&ctr_drbg);
            mbedtls_entropy_init(&entropy);

            const char *pers = "k93reader_tls";
            int ret = mbedtls_ctr_drbg_seed(&ctr_drbg, mbedtls_entropy_func, &entropy,
                                            (const unsigned char *)pers, strlen(pers));
            if (ret != 0) {
                resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                             userInfo:@{NSLocalizedDescriptionKey: @"mbedTLS DRBG init failed"}];
                goto cleanup;
            }

            mbedtls_x509_crt_parse(&cacert, (const unsigned char *)k93_ca_bundle_pem,
                                   k93_ca_bundle_pem_len);

            ret = mbedtls_net_connect(&server_fd, host.UTF8String, portStr.UTF8String, MBEDTLS_NET_PROTO_TCP);
            if (ret != 0) {
                resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                             userInfo:@{NSLocalizedDescriptionKey: @"TCP connect failed"}];
                goto cleanup;
            }

            ret = mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT,
                                              MBEDTLS_SSL_TRANSPORT_STREAM,
                                              MBEDTLS_SSL_PRESET_DEFAULT);
            if (ret != 0) {
                resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                             userInfo:@{NSLocalizedDescriptionKey: @"mbedTLS config failed"}];
                goto cleanup;
            }

            mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
            mbedtls_ssl_conf_ca_chain(&conf, &cacert, NULL);
            mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &ctr_drbg);

            ret = mbedtls_ssl_setup(&ssl, &conf);
            if (ret == 0) {
                ret = mbedtls_ssl_set_hostname(&ssl, host.UTF8String);
            }
            if (ret != 0) {
                resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                             userInfo:@{NSLocalizedDescriptionKey: @"mbedTLS setup failed"}];
                goto cleanup;
            }

            mbedtls_ssl_set_bio(&ssl, &server_fd, mbedtls_net_send, mbedtls_net_recv, NULL);

            while ((ret = mbedtls_ssl_handshake(&ssl)) != 0) {
                if (ret != MBEDTLS_ERR_SSL_WANT_READ && ret != MBEDTLS_ERR_SSL_WANT_WRITE) {
                    char errbuf[128] = {0};
                    mbedtls_strerror(ret, errbuf, sizeof(errbuf));
                    NSString *msg = [NSString stringWithFormat:@"TLS handshake failed: %s", errbuf];
                    resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                 userInfo:@{NSLocalizedDescriptionKey: msg}];
                    goto cleanup;
                }
            }

            {
                NSMutableString *reqHdr = [NSMutableString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: %@\r\nUser-Agent: K93Reader/0.1\r\nConnection: close\r\n",
                                           method, path, host];
                for (NSString *k in headers) {
                    [reqHdr appendFormat:@"%@: %@\r\n", k, headers[k]];
                }
                if (body.length > 0) {
                    [reqHdr appendFormat:@"Content-Length: %lu\r\n", (unsigned long)body.length];
                }
                [reqHdr appendString:@"\r\n"];

                NSMutableData *wire = [[reqHdr dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
                if (body.length > 0) {
                    [wire appendData:body];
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
                        goto cleanup;
                    }
                }

                NSMutableData *headerAcc = [NSMutableData data];
                NSMutableData *bodyAcc = destPath ? nil : [NSMutableData data];
                FILE *outFP = NULL;
                NSString *tmpPath = destPath ? [destPath stringByAppendingString:@".k93dl"] : nil;
                BOOL headersParsed = NO;
                int64_t expectedLen = -1;
                int64_t receivedBody = 0;

                unsigned char rbuf[16384];
                for (;;) {
                    ret = mbedtls_ssl_read(&ssl, rbuf, sizeof(rbuf));
                    if (ret == MBEDTLS_ERR_SSL_WANT_READ || ret == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
                    if (ret == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY || ret == 0) break;
                    if (ret < 0) {
                        if (!headersParsed) {
                            resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain code:ret
                                                         userInfo:@{NSLocalizedDescriptionKey: @"TLS read failed"}];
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
                                headersParsed = YES;
                                if (tmpPath && resp.statusCode >= 200 && resp.statusCode < 300) {
                                    outFP = fopen(tmpPath.UTF8String, "wb");
                                }
                                NSUInteger bodyStart = i + 4;
                                if (bodyStart < hl) {
                                    const uint8_t *remPtr = hb + bodyStart;
                                    size_t remLen = hl - bodyStart;
                                    if (outFP) {
                                        fwrite(remPtr, 1, remLen, outFP);
                                    } else if (bodyAcc) {
                                        [bodyAcc appendBytes:remPtr length:remLen];
                                    }
                                    receivedBody += (int64_t)remLen;
                                }
                                break;
                            }
                        }
                    } else {
                        if (outFP) {
                            fwrite(chunkPtr, 1, chunkLen, outFP);
                        } else if (bodyAcc) {
                            [bodyAcc appendBytes:chunkPtr length:chunkLen];
                        }
                        receivedBody += (int64_t)chunkLen;
                        if (progress) {
                            int64_t rx = receivedBody;
                            int64_t ex = expectedLen;
                            dispatch_async(dispatch_get_main_queue(), ^{
                                progress(rx, ex);
                            });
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

        cleanup:
            mbedtls_net_free(&server_fd);
            mbedtls_x509_crt_free(&cacert);
            mbedtls_ssl_free(&ssl);
            mbedtls_ssl_config_free(&conf);
            mbedtls_ctr_drbg_free(&ctr_drbg);
            mbedtls_entropy_free(&entropy);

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

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    if ([url.scheme.lowercaseString isEqualToString:@"https"]) {
        [self performMbedTLSRequest:method
                                url:url
                            headers:headers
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
    [req setValue:@"K93Reader/0.1" forHTTPHeaderField:@"User-Agent"];
    for (NSString *k in headers) {
        [req setValue:headers[k] forHTTPHeaderField:k];
    }

    NSURLSessionDataTask *task =
        [self.session dataTaskWithRequest:req
                        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        K93HTTPResponse *resp = [[K93HTTPResponse alloc] init];
        resp.body = data;
        resp.error = error;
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

#if defined(HAVE_MBEDTLS) && HAVE_MBEDTLS
    if ([url.scheme.lowercaseString isEqualToString:@"https"]) {
        [self performMbedTLSRequest:@"GET"
                                url:url
                            headers:headers
                               body:nil
                           destPath:destPath
                           progress:progress
                         completion:^(K93HTTPResponse *resp) {
            BOOL ok = (!resp.error && resp.statusCode >= 200 && resp.statusCode < 300);
            if (completion) completion(ok, resp.statusCode, resp.error);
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
    [req setValue:@"K93Reader/0.1" forHTTPHeaderField:@"User-Agent"];
    for (NSString *k in headers) {
        [req setValue:headers[k] forHTTPHeaderField:k];
    }

    NSURLSessionDataTask *task = [dlSession dataTaskWithRequest:req];
    [task resume];
}

@end
