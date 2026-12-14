#import "K93KoSyncClient.h"
#import "K93HTTPClient.h"
#import "../engines/K93PartialMD5.h"

static NSString * const kK93KoSyncServerKey   = @"K93KoSyncServerURL";
static NSString * const kK93KoSyncUserKey     = @"K93KoSyncUsername";
static NSString * const kK93KoSyncPassMD5Key  = @"K93KoSyncPasswordMD5";
static NSString * const kK93KoSyncDeviceIDKey = @"K93KoSyncDeviceID";
static NSString * const kK93KoSyncErrorDomain = @"org.olekkut.k93reader.kosync";

@implementation K93KoSyncProgress
@end

@interface K93KoSyncClient ()
@property (nonatomic, copy, readwrite) NSString *passwordMD5;
@property (nonatomic, copy, readwrite) NSString *deviceId;
@end

@implementation K93KoSyncClient

+ (instancetype)sharedClient {
    static K93KoSyncClient *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93KoSyncClient alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        _serverURL = [ud stringForKey:kK93KoSyncServerKey] ?: @"https://sync.koreader.rocks";
        _username = [ud stringForKey:kK93KoSyncUserKey] ?: @"";
        _passwordMD5 = [ud stringForKey:kK93KoSyncPassMD5Key] ?: @"";

        NSString *devId = [ud stringForKey:kK93KoSyncDeviceIDKey];
        if (devId.length == 0) {
            devId = [[NSUUID UUID] UUIDString];
            [ud setObject:devId forKey:kK93KoSyncDeviceIDKey];
            [ud synchronize];
        }
        _deviceId = devId;
    }
    return self;
}

- (BOOL)isConfigured {
    return (self.serverURL.length > 0 && self.username.length > 0 && self.passwordMD5.length == K93_MD5_HEX_LEN);
}

- (void)configureServerURL:(NSString *)serverURL
                  username:(NSString *)username
             plainPassword:(nullable NSString *)plainPassword {
    NSString *trimmedURL = [serverURL stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmedURL hasSuffix:@"/"]) {
        trimmedURL = [trimmedURL substringToIndex:trimmedURL.length - 1];
    }
    self.serverURL = trimmedURL.length > 0 ? trimmedURL : @"https://sync.koreader.rocks";
    self.username = [username stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";

    if (plainPassword.length > 0) {
        NSData *pwData = [plainPassword dataUsingEncoding:NSUTF8StringEncoding];
        char hex[K93_MD5_HEX_LEN + 1];
        k93_md5_hex((const uint8_t *)pwData.bytes, pwData.length, hex);
        self.passwordMD5 = [NSString stringWithUTF8String:hex];
    }

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:self.serverURL forKey:kK93KoSyncServerKey];
    [ud setObject:self.username forKey:kK93KoSyncUserKey];
    [ud setObject:self.passwordMD5 forKey:kK93KoSyncPassMD5Key];
    [ud synchronize];
}

+ (nullable NSString *)partialMD5ForFileAtPath:(NSString *)filePath {
    if (filePath.length == 0) return nil;
    char hex[K93_MD5_HEX_LEN + 1];
    if (k93_partial_md5_file(filePath.UTF8String, hex) != 0) {
        return nil;
    }
    return [NSString stringWithUTF8String:hex];
}

- (NSDictionary *)buildProgressPayloadForDocumentHash:(NSString *)docHash
                                       progressString:(NSString *)progressString
                                           percentage:(double)percentage {
    double clamped = percentage;
    if (clamped < 0.0) clamped = 0.0;
    if (clamped > 1.0) clamped = 1.0;
    return @{
        @"document": docHash ?: @"",
        @"progress": progressString ?: @"0",
        @"percentage": @(clamped),
        @"device": @"K93Reader-iPad2",
        @"device_id": self.deviceId ?: @"k93reader"
    };
}

- (NSDictionary<NSString *, NSString *> *)authHeaders {
    return @{
        @"Accept": @"application/vnd.koreader.v1+json",
        @"Content-Type": @"application/json",
        @"x-auth-user": self.username ?: @"",
        @"x-auth-key": self.passwordMD5 ?: @""
    };
}

- (void)pushProgressForFileAtPath:(NSString *)filePath
                   progressString:(NSString *)progressString
                       percentage:(double)percentage
                       completion:(void (^)(BOOL success, NSError * _Nullable error))completion {
    if (!self.isConfigured) {
        NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                           code:-1
                                       userInfo:@{NSLocalizedDescriptionKey: @"Configure KOReader Sync username & password first."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, err);
        });
        return;
    }

    NSString *docHash = [K93KoSyncClient partialMD5ForFileAtPath:filePath];
    if (!docHash) {
        NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                           code:-2
                                       userInfo:@{NSLocalizedDescriptionKey: @"Could not compute document partial MD5."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, err);
        });
        return;
    }

    NSDictionary *payload = [self buildProgressPayloadForDocumentHash:docHash
                                                       progressString:progressString
                                                           percentage:percentage];
    NSError *jsonErr = nil;
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&jsonErr];
    if (!body) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, jsonErr);
        });
        return;
    }

    NSString *url = [NSString stringWithFormat:@"%@/syncs/progress", self.serverURL];
    [[K93HTTPClient sharedClient] requestWithMethod:@"PUT"
                                          urlString:url
                                            headers:[self authHeaders]
                                               body:body
                                         completion:^(K93HTTPResponse *response) {
        if (response.error) {
            if (completion) completion(NO, response.error);
            return;
        }
        if (response.statusCode >= 200 && response.statusCode < 300) {
            if (completion) completion(YES, nil);
        } else {
            NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                               code:response.statusCode
                                           userInfo:@{NSLocalizedDescriptionKey:
                                                          [NSString stringWithFormat:@"Sync push failed (HTTP %ld)", (long)response.statusCode]}];
            if (completion) completion(NO, err);
        }
    }];
}

- (void)pullProgressForFileAtPath:(NSString *)filePath
                       completion:(void (^)(K93KoSyncProgress * _Nullable remote, NSError * _Nullable error))completion {
    if (!self.isConfigured) {
        NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                           code:-1
                                       userInfo:@{NSLocalizedDescriptionKey: @"Configure KOReader Sync username & password first."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, err);
        });
        return;
    }

    NSString *docHash = [K93KoSyncClient partialMD5ForFileAtPath:filePath];
    if (!docHash) {
        NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                           code:-2
                                       userInfo:@{NSLocalizedDescriptionKey: @"Could not compute document partial MD5."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, err);
        });
        return;
    }

    NSString *url = [NSString stringWithFormat:@"%@/syncs/progress/%@", self.serverURL, docHash];
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:url
                                            headers:[self authHeaders]
                                               body:nil
                                         completion:^(K93HTTPResponse *response) {
        if (response.error) {
            if (completion) completion(nil, response.error);
            return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300 || !response.body) {
            NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                               code:response.statusCode
                                           userInfo:@{NSLocalizedDescriptionKey:
                                                          [NSString stringWithFormat:@"Sync pull failed (HTTP %ld)", (long)response.statusCode]}];
            if (completion) completion(nil, err);
            return;
        }
        NSError *jsonErr = nil;
        id obj = [NSJSONSerialization JSONObjectWithData:response.body options:0 error:&jsonErr];
        if (![obj isKindOfClass:[NSDictionary class]]) {
            if (completion) completion(nil, jsonErr ?: [NSError errorWithDomain:kK93KoSyncErrorDomain
                                                                           code:-3
                                                                       userInfo:@{NSLocalizedDescriptionKey: @"Invalid kosync JSON response"}]);
            return;
        }
        NSDictionary *dict = (NSDictionary *)obj;
        if (!dict[@"percentage"] && !dict[@"progress"]) {
            if (completion) completion(nil, nil);
            return;
        }
        K93KoSyncProgress *prog = [[K93KoSyncProgress alloc] init];
        prog.documentHash = docHash;
        prog.progressString = [dict[@"progress"] description] ?: @"";
        prog.percentage = [dict[@"percentage"] doubleValue];
        prog.deviceName = [dict[@"device"] isKindOfClass:[NSString class]] ? dict[@"device"] : @"Remote";
        prog.timestamp = [dict[@"timestamp"] doubleValue];
        if (completion) completion(prog, nil);
    }];
}

@end
