#import <Foundation/Foundation.h>
#import "net/K93NetClient.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93CustomWikDictIndexURLKey;
FOUNDATION_EXPORT NSString * const K93CustomWiktionaryHostKey;
FOUNDATION_EXPORT NSString * const K93CustomCABundleURLKey;

@interface K93HTTPResponse : NSObject
@property (nonatomic, assign) NSInteger statusCode;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, strong, nullable) NSData *body;
@property (nonatomic, strong, nullable) NSError *error;
@property (nonatomic, copy, nullable) NSString *finalURLString;
@property (nonatomic, copy, nullable) NSString *tlsVersion;
@property (nonatomic, copy, nullable) NSString *tlsCipher;
@property (nonatomic, assign) BOOL reusedConnection;
@property (nonatomic, assign) BOOL tlsSessionResumed;
@property (nonatomic, assign) uint32_t dnsMs;
@property (nonatomic, assign) uint32_t tcpMs;
@property (nonatomic, assign) uint32_t tlsMs;
@property (nonatomic, assign) uint32_t ttfbMs;
@property (nonatomic, assign) uint32_t totalMs;
@end

typedef void (^K93HTTPCompletionBlock)(K93HTTPResponse *response);
typedef void (^K93HTTPProgressBlock)(int64_t bytesReceived, int64_t expectedBytes);
typedef void (^K93HTTPDownloadCompletionBlock)(BOOL success, NSInteger statusCode, NSError * _Nullable error);

/*
 * K93HTTPClient (v1.1.0)
 * Reader-facing networking facade backed by K93ApplianceKit v2.0.0's K93NetClient
 * (HTTP/1.1 Keep-Alive connection pool, TLS 1.3 session resumption, updatable
 * Mozilla Root CA store, and zero-secret stage telemetry).
 */
@interface K93HTTPClient : NSObject

+ (instancetype)sharedClient;

/* Default User-Agent ("K93Reader/1.1 (iPad2; OPDS/1.2)") and Mozilla CA bundle URL. */
+ (NSString *)defaultUserAgent;
+ (NSString *)defaultCABundleURLString;

/* Reports whether static embedded mbedTLS (TLS 1.2/1.3) was compiled into this binary. */
+ (BOOL)hasEmbeddedTLS;
+ (NSString *)tlsBackendDescription;
+ (NSInteger)loadedRootCACount;
+ (BOOL)verifyEmbeddedTLSContext:(NSString * _Nullable * _Nullable)outDetails;

/* K93ApplianceKit v2.0.0 Keep-Alive connection pool & TLS 1.3 session resumption diagnostics. */
+ (K93NetPoolStatistics *)poolStatistics;
+ (NSUInteger)drainConnectionPool;
+ (void)clearTLSSessionCache;

/* Updatable TLS Root CA Bundle management ("Immortal App"). */
+ (NSString *)certsDirectoryPath;
+ (void)setCustomCertsDirectoryPath:(nullable NSString *)path;
+ (K93CABundleMetadata *)currentCABundleMetadata;

/* Thread-safe hot-reload of Mbed TLS CA chain from .certs/ and bundled roots (zero restart). */
+ (BOOL)reloadTrustedCABundle;
- (BOOL)reloadTrustedCABundle;

/* Validates PEM data via k93_ca_validate_pem, atomically writes to .certs/<fileName>
 * (nil/empty fileName writes cacert.pem), and hot-reloads the trusted CA chain.
 */
+ (BOOL)installCABundlePEMData:(NSData *)pemData
                      fileName:(nullable NSString *)fileName
                     certCount:(nullable NSInteger *)outCertCount
                         error:(NSError * _Nullable * _Nullable)error;

/* Removes user override .certs/cacert.pem (and optionally extra *.pem files) and hot-reloads bundled CAs. */
+ (BOOL)resetToBundledCABundle:(NSError * _Nullable * _Nullable)error;
+ (BOOL)resetToBundledCABundleIncludingExtras:(BOOL)removeExtras
                                        error:(NSError * _Nullable * _Nullable)error;

/* Downloads a PEM CA bundle (nil/empty url defaults to caBundleUpdateURL / https://curl.se/ca/cacert.pem),
 * validates via k93_ca_validate_pem BEFORE atomically swapping .certs/cacert.pem, and hot-reloads.
 * Completion runs on main queue.
 */
- (void)updateCABundleFromURL:(nullable NSString *)urlString
                   completion:(K93CABundleUpdateCompletionBlock)completion;

/* Editable future-proofing endpoint preferences (persisted in NSUserDefaults). */
+ (NSString *)wikDictIndexURL;
+ (void)setWikDictIndexURL:(nullable NSString *)urlString;
+ (NSString *)wiktionaryHost;
+ (void)setWiktionaryHost:(nullable NSString *)host;
+ (NSString *)defaultKoSyncURL;
+ (void)setDefaultKoSyncURL:(nullable NSString *)urlString;
+ (NSString *)caBundleUpdateURL;
+ (void)setCABundleUpdateURL:(nullable NSString *)urlString;

/* Returns "Basic <base64(username:password)>" or nil when both fields are empty. */
+ (nullable NSString *)basicAuthHeaderForUsername:(nullable NSString *)username
                                         password:(nullable NSString *)password;

/* Perform an HTTP/HTTPS request (GET, POST, PUT, DELETE) using Keep-Alive pool + TLS resumption.
 * Completion runs on main queue. */
- (void)requestWithMethod:(NSString *)method
                urlString:(NSString *)urlString
                  headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                     body:(nullable NSData *)body
               completion:(K93HTTPCompletionBlock)completion;

/* Perform an HTTP/HTTPS request with optional HTTP Basic Auth credentials. */
- (void)requestWithMethod:(NSString *)method
                urlString:(NSString *)urlString
                  headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                     body:(nullable NSData *)body
                 username:(nullable NSString *)username
                 password:(nullable NSString *)password
               completion:(K93HTTPCompletionBlock)completion;

/* Stream a remote HTTP/HTTPS resource straight to a local file path without full-file RAM buffering. */
- (void)downloadURLString:(NSString *)urlString
               toFilePath:(NSString *)destPath
                  headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                 progress:(nullable K93HTTPProgressBlock)progress
               completion:(K93HTTPDownloadCompletionBlock)completion;

/* Stream a remote HTTP/HTTPS resource with optional HTTP Basic Auth credentials. */
- (void)downloadURLString:(NSString *)urlString
               toFilePath:(NSString *)destPath
                  headers:(nullable NSDictionary<NSString *, NSString *> *)headers
                 username:(nullable NSString *)username
                 password:(nullable NSString *)password
                 progress:(nullable K93HTTPProgressBlock)progress
               completion:(K93HTTPDownloadCompletionBlock)completion;

@end

NS_ASSUME_NONNULL_END
