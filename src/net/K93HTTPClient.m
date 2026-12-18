#import "K93HTTPClient.h"
#import "K93KoSyncClient.h"
#import "../core/K93ReaderTelemetry.h"

NSString * const K93CustomWikDictIndexURLKey = @"k93_custom_wikdict_index_url";
NSString * const K93CustomWiktionaryHostKey  = @"k93_custom_wiktionary_host";
NSString * const K93CustomCABundleURLKey     = @"k93_custom_ca_bundle_url";

static NSString * const kK93KoSyncServerURLPrefKey = @"K93KoSyncServerURL";
static NSString * const kK93DefaultWikDictURL      = @"https://download.wikdict.com/dictionaries/stardict/";
static NSString * const kK93DefaultWiktionaryHost  = @"wiktionary.org";
static NSString * const kK93DefaultKoSyncURL       = @"https://sync.koreader.rocks";
static NSString * const kK93DefaultCertsDir        = @"/var/mobile/Documents/K93Reader/.certs";
static NSString * const kK93HTTPErrorDomain        = @"org.olekkut.k93reader.http";
static NSString * const kK93UserAgent              = @"K93Reader/1.1 (iPad2; OPDS/1.2)";

@implementation K93HTTPResponse
@end

static void k93_http_ensure_kit_configured(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        [K93NetClient setCertsDirectoryPath:kK93DefaultCertsDir];
        K93NetClient *net = [K93NetClient sharedClient];
        net.userAgent = kK93UserAgent;
        net.keepAliveEnabled = YES;
        net.maxIdleConnections = 6;
        net.idleConnectionTTLSeconds = 30.0;
        net.sessionResumptionEnabled = YES;
    });
}

static NSDictionary<NSString *, NSString *> *k93_http_merge_headers_with_auth(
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

static K93HTTPResponse *k93_http_wrap_response(K93NetResponse *netResp, NSString *fallbackURL) {
    K93HTTPResponse *resp = [[K93HTTPResponse alloc] init];
    resp.statusCode = netResp.statusCode;
    resp.headers = netResp.headers ?: @{};
    resp.body = netResp.body;
    resp.error = netResp.error;
    resp.finalURLString = netResp.finalURLString.length > 0 ? netResp.finalURLString : fallbackURL;
    resp.tlsVersion = netResp.tlsVersion;
    resp.tlsCipher = netResp.tlsCipher;
    resp.reusedConnection = netResp.reusedConnection;
    resp.tlsSessionResumed = netResp.tlsSessionResumed;
    resp.dnsMs = netResp.dnsMs;
    resp.tcpMs = netResp.tcpMs;
    resp.tlsMs = netResp.tlsMs;
    resp.ttfbMs = netResp.ttfbMs;
    resp.totalMs = netResp.totalMs;
    return resp;
}

@implementation K93HTTPClient

+ (void)initialize {
    if (self == [K93HTTPClient class]) {
        k93_http_ensure_kit_configured();
    }
}

+ (instancetype)sharedClient {
    static K93HTTPClient *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        k93_http_ensure_kit_configured();
        shared = [[K93HTTPClient alloc] init];
    });
    return shared;
}

+ (NSString *)defaultUserAgent {
    return kK93UserAgent;
}

+ (NSString *)defaultCABundleURLString {
    return [K93NetClient defaultCABundleURLString];
}

+ (BOOL)hasEmbeddedTLS {
    k93_http_ensure_kit_configured();
    return [K93NetClient hasEmbeddedTLS];
}

+ (NSString *)tlsBackendDescription {
    k93_http_ensure_kit_configured();
    return [K93NetClient tlsBackendDescription];
}

+ (NSInteger)loadedRootCACount {
    k93_http_ensure_kit_configured();
    return [K93NetClient loadedRootCACount];
}

+ (BOOL)verifyEmbeddedTLSContext:(NSString * _Nullable * _Nullable)outDetails {
    k93_http_ensure_kit_configured();
    return [K93NetClient verifyEmbeddedTLSContext:outDetails];
}

+ (K93NetPoolStatistics *)poolStatistics {
    k93_http_ensure_kit_configured();
    return [[K93NetClient sharedClient] poolStatistics];
}

+ (NSUInteger)drainConnectionPool {
    k93_http_ensure_kit_configured();
    return [[K93NetClient sharedClient] drainConnectionPool];
}

+ (void)clearTLSSessionCache {
    k93_http_ensure_kit_configured();
    [[K93NetClient sharedClient] clearTLSSessionCache];
}

#pragma mark - Updatable TLS Root CA Bundle Management

+ (NSString *)certsDirectoryPath {
    k93_http_ensure_kit_configured();
    return [K93NetClient certsDirectoryPath];
}

+ (void)setCustomCertsDirectoryPath:(nullable NSString *)path {
    k93_http_ensure_kit_configured();
    NSString *trimmed = [path stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [K93NetClient setCertsDirectoryPath:(trimmed.length > 0 ? trimmed : kK93DefaultCertsDir)];
}

+ (K93CABundleMetadata *)currentCABundleMetadata {
    k93_http_ensure_kit_configured();
    return [K93NetClient currentCABundleMetadata];
}

+ (BOOL)reloadTrustedCABundle {
    k93_http_ensure_kit_configured();
    return [K93NetClient reloadTrustedCABundle];
}

- (BOOL)reloadTrustedCABundle {
    return [[self class] reloadTrustedCABundle];
}

+ (BOOL)installCABundlePEMData:(NSData *)pemData
                      fileName:(nullable NSString *)fileName
                     certCount:(nullable NSInteger *)outCertCount
                         error:(NSError * _Nullable * _Nullable)error {
    k93_http_ensure_kit_configured();
    return [K93NetClient installCABundlePEMData:pemData
                                       fileName:fileName
                                      certCount:outCertCount
                                          error:error];
}

+ (BOOL)resetToBundledCABundle:(NSError * _Nullable * _Nullable)error {
    return [self resetToBundledCABundleIncludingExtras:NO error:error];
}

+ (BOOL)resetToBundledCABundleIncludingExtras:(BOOL)removeExtras
                                        error:(NSError * _Nullable * _Nullable)error {
    k93_http_ensure_kit_configured();
    return [K93NetClient resetCABundleToBundledIncludingExtras:removeExtras error:error];
}

- (void)updateCABundleFromURL:(nullable NSString *)urlString
                   completion:(K93CABundleUpdateCompletionBlock)completion {
    k93_http_ensure_kit_configured();
    NSString *trimmed = [urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *targetURL = (trimmed.length > 0) ? trimmed : [K93HTTPClient caBundleUpdateURL];
    [[K93NetClient sharedClient] updateCABundleFromURL:targetURL completion:completion];
}

#pragma mark - Editable Future-Proofing Endpoint Preferences

+ (NSString *)wikDictIndexURL {
    NSString *saved = [[[NSUserDefaults standardUserDefaults] stringForKey:K93CustomWikDictIndexURLKey]
                       stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return (saved.length > 0) ? saved : kK93DefaultWikDictURL;
}

+ (void)setWikDictIndexURL:(nullable NSString *)urlString {
    NSString *trimmed = [urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (trimmed.length == 0 || [trimmed isEqualToString:kK93DefaultWikDictURL]) {
        [ud removeObjectForKey:K93CustomWikDictIndexURLKey];
    } else {
        if (![trimmed hasSuffix:@"/"]) {
            trimmed = [trimmed stringByAppendingString:@"/"];
        }
        [ud setObject:trimmed forKey:K93CustomWikDictIndexURLKey];
    }
    [ud synchronize];
}

+ (NSString *)wiktionaryHost {
    NSString *saved = [[[NSUserDefaults standardUserDefaults] stringForKey:K93CustomWiktionaryHostKey]
                       stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return (saved.length > 0) ? saved : kK93DefaultWiktionaryHost;
}

+ (void)setWiktionaryHost:(nullable NSString *)host {
    NSString *trimmed = [host stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmed hasPrefix:@"https://"]) trimmed = [trimmed substringFromIndex:8];
    while ([trimmed hasPrefix:@"http://"]) trimmed = [trimmed substringFromIndex:7];
    while ([trimmed hasSuffix:@"/"]) trimmed = [trimmed substringToIndex:trimmed.length - 1];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (trimmed.length == 0 || [trimmed isEqualToString:kK93DefaultWiktionaryHost]) {
        [ud removeObjectForKey:K93CustomWiktionaryHostKey];
    } else {
        [ud setObject:trimmed forKey:K93CustomWiktionaryHostKey];
    }
    [ud synchronize];
}

+ (NSString *)defaultKoSyncURL {
    NSString *saved = [[[NSUserDefaults standardUserDefaults] stringForKey:kK93KoSyncServerURLPrefKey]
                       stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return (saved.length > 0) ? saved : kK93DefaultKoSyncURL;
}

+ (void)setDefaultKoSyncURL:(nullable NSString *)urlString {
    NSString *trimmed = [urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmed hasSuffix:@"/"]) {
        trimmed = [trimmed substringToIndex:trimmed.length - 1];
    }
    NSString *eff = (trimmed.length > 0) ? trimmed : kK93DefaultKoSyncURL;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:eff forKey:kK93KoSyncServerURLPrefKey];
    [ud synchronize];
    [K93KoSyncClient sharedClient].serverURL = eff;
}

+ (NSString *)caBundleUpdateURL {
    NSString *saved = [[[NSUserDefaults standardUserDefaults] stringForKey:K93CustomCABundleURLKey]
                       stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return (saved.length > 0) ? saved : [K93NetClient defaultCABundleURLString];
}

+ (void)setCABundleUpdateURL:(nullable NSString *)urlString {
    NSString *trimmed = [urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (trimmed.length == 0 || [trimmed isEqualToString:[K93NetClient defaultCABundleURLString]]) {
        [ud removeObjectForKey:K93CustomCABundleURLKey];
        [K93NetClient setCABundleUpdateURL:nil];
    } else {
        [ud setObject:trimmed forKey:K93CustomCABundleURLKey];
        [K93NetClient setCABundleUpdateURL:trimmed];
    }
    [ud synchronize];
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

#pragma mark - HTTP / HTTPS Requests & Streaming Downloads (Keep-Alive + TLS Resumption)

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
    k93_http_ensure_kit_configured();

    if (password.length > 0) {
        [K93ReaderTelemetry registerSensitiveValue:password];
    }

    NSURL *parsed = [NSURL URLWithString:urlString ?: @""];
    if (!parsed || parsed.host.length == 0) {
        K93HTTPResponse *resp = [[K93HTTPResponse alloc] init];
        resp.error = [NSError errorWithDomain:kK93HTTPErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid URL"}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(resp);
        });
        return;
    }

    K93NetRequest *req = [K93NetRequest requestWithMethod:(method.length > 0 ? method : @"GET")
                                                urlString:urlString];
    req.headers = headers;
    req.body = body;
    req.username = username;
    req.password = password;
    req.timeoutSeconds = 20.0;
    req.followRedirects = YES;
    req.maxRedirects = 5;
    req.acceptGzip = YES;
    req.allowSelfSigned = NO;
    req.disableKeepAlive = NO;

    [[K93NetClient sharedClient] request:req completion:^(K93NetResponse *netResp) {
        K93HTTPResponse *resp = k93_http_wrap_response(netResp, urlString);
        if (completion) completion(resp);
    }];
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
    k93_http_ensure_kit_configured();

    if (password.length > 0) {
        [K93ReaderTelemetry registerSensitiveValue:password];
    }

    NSURL *parsed = [NSURL URLWithString:urlString ?: @""];
    if (!parsed || parsed.host.length == 0) {
        NSError *err = [NSError errorWithDomain:kK93HTTPErrorDomain
                                           code:-1
                                       userInfo:@{NSLocalizedDescriptionKey: @"Invalid download URL"}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, 0, err);
        });
        return;
    }

    NSDictionary<NSString *, NSString *> *effHeaders = k93_http_merge_headers_with_auth(headers, username, password);
    [[K93NetClient sharedClient] downloadURLString:urlString
                                        toFilePath:destPath
                                           headers:effHeaders
                                          progress:progress
                                        completion:completion];
}

@end
