#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface K93HTTPResponse : NSObject
@property (nonatomic, assign) NSInteger statusCode;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, strong, nullable) NSData *body;
@property (nonatomic, strong, nullable) NSError *error;
@property (nonatomic, copy, nullable) NSString *finalURLString;
@end

typedef void (^K93HTTPCompletionBlock)(K93HTTPResponse *response);
typedef void (^K93HTTPProgressBlock)(int64_t bytesReceived, int64_t expectedBytes);
typedef void (^K93HTTPDownloadCompletionBlock)(BOOL success, NSInteger statusCode, NSError * _Nullable error);

@interface K93HTTPClient : NSObject

+ (instancetype)sharedClient;

/* Reports whether static embedded mbedTLS (TLS 1.2/1.3) was compiled into this binary. */
+ (BOOL)hasEmbeddedTLS;
+ (NSString *)tlsBackendDescription;
+ (NSInteger)loadedRootCACount;
+ (BOOL)verifyEmbeddedTLSContext:(NSString * _Nullable * _Nullable)outDetails;

/* Returns "Basic <base64(username:password)>" or nil when both fields are empty. */
+ (nullable NSString *)basicAuthHeaderForUsername:(nullable NSString *)username
                                         password:(nullable NSString *)password;

/* Perform an HTTP/HTTPS request (GET, POST, PUT, DELETE). Completion runs on main queue. */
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
