#import "K93KoSyncClient.h"
#import "K93HTTPClient.h"
#import "../engines/K93PartialMD5.h"

static NSString * const kK93KoSyncServerKey   = @"K93KoSyncServerURL";
static NSString * const kK93KoSyncUserKey     = @"K93KoSyncUsername";
static NSString * const kK93KoSyncPassMD5Key  = @"K93KoSyncPasswordMD5";
static NSString * const kK93KoSyncDeviceIDKey = @"K93KoSyncDeviceID";
static NSString * const kK93KoSyncErrorDomain = @"org.olekkut.k93reader.kosync";

static NSString *k93_kosync_friendlyHTTPError(NSString *op, NSInteger statusCode) {
    if (statusCode == 401 || statusCode == 403) {
        return @"Authentication failed. Check your KOReader Sync username and password.";
    }
    if (statusCode == 404) {
        return @"No remote reading progress found for this book yet.";
    }
    if (statusCode >= 500) {
        return [NSString stringWithFormat:@"Sync server returned an error (HTTP %ld). Try again later.", (long)statusCode];
    }
    return [NSString stringWithFormat:@"Sync %@ failed (HTTP %ld).", op, (long)statusCode];
}

@implementation K93KoSyncProgress
@end

@interface K93KoSyncClient ()
@property (nonatomic, copy, readwrite) NSString *passwordMD5;
@property (nonatomic, copy, readwrite) NSString *deviceId;
@property (nonatomic, copy, readwrite, nullable) NSString *lastSyncStatusMessage;
@property (nonatomic, strong, readwrite, nullable) NSDate *lastSyncDate;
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

- (void)clearCredentials {
    self.username = @"";
    self.passwordMD5 = @"";
    self.lastSyncStatusMessage = nil;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud removeObjectForKey:kK93KoSyncUserKey];
    [ud removeObjectForKey:kK93KoSyncPassMD5Key];
    [ud synchronize];
}

- (void)testConnectionWithCompletion:(void (^)(BOOL reachable, NSString *statusMessage))completion {
    if (!self.isConfigured) {
        NSString *msg = @"Enter your KOReader Sync server URL, username, and password first.";
        self.lastSyncStatusMessage = msg;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, msg);
        });
        return;
    }

    NSString *url = [NSString stringWithFormat:@"%@/users/auth", self.serverURL];
    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:url
                                            headers:[self authHeaders]
                                               body:nil
                                         completion:^(K93HTTPResponse *response) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (response.error) {
            NSString *msg = response.error.localizedDescription ?: @"Unable to reach KOReader Sync server.";
            strongSelf.lastSyncStatusMessage = msg;
            if (completion) completion(NO, msg);
            return;
        }
        if (response.statusCode >= 200 && response.statusCode < 300) {
            NSString *msg = [NSString stringWithFormat:@"Authenticated as %@ (%@)",
                             strongSelf.username ?: @"", [K93HTTPClient tlsBackendDescription]];
            strongSelf.lastSyncStatusMessage = msg;
            strongSelf.lastSyncDate = [NSDate date];
            if (completion) completion(YES, msg);
        } else {
            NSString *msg = k93_kosync_friendlyHTTPError(@"auth", response.statusCode);
            strongSelf.lastSyncStatusMessage = msg;
            if (completion) completion(NO, msg);
        }
    }];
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
        NSString *msg = @"Configure KOReader Sync username & password first.";
        self.lastSyncStatusMessage = msg;
        NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                           code:-1
                                       userInfo:@{NSLocalizedDescriptionKey: msg}];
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
    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] requestWithMethod:@"PUT"
                                          urlString:url
                                            headers:[self authHeaders]
                                               body:body
                                         completion:^(K93HTTPResponse *response) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (response.error) {
            strongSelf.lastSyncStatusMessage = response.error.localizedDescription;
            if (completion) completion(NO, response.error);
            return;
        }
        if (response.statusCode >= 200 && response.statusCode < 300) {
            strongSelf.lastSyncDate = [NSDate date];
            strongSelf.lastSyncStatusMessage = [NSString stringWithFormat:@"Pushed %.0f%% progress", percentage * 100.0];
            if (completion) completion(YES, nil);
        } else {
            NSString *msg = k93_kosync_friendlyHTTPError(@"push", response.statusCode);
            strongSelf.lastSyncStatusMessage = msg;
            NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                               code:response.statusCode
                                           userInfo:@{NSLocalizedDescriptionKey: msg}];
            if (completion) completion(NO, err);
        }
    }];
}

- (void)pullProgressForFileAtPath:(NSString *)filePath
                       completion:(void (^)(K93KoSyncProgress * _Nullable remote, NSError * _Nullable error))completion {
    if (!self.isConfigured) {
        NSString *msg = @"Configure KOReader Sync username & password first.";
        self.lastSyncStatusMessage = msg;
        NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                           code:-1
                                       userInfo:@{NSLocalizedDescriptionKey: msg}];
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
    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:url
                                            headers:[self authHeaders]
                                               body:nil
                                         completion:^(K93HTTPResponse *response) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (response.error) {
            strongSelf.lastSyncStatusMessage = response.error.localizedDescription;
            if (completion) completion(nil, response.error);
            return;
        }
        if (response.statusCode == 404) {
            strongSelf.lastSyncStatusMessage = @"No remote progress saved yet";
            if (completion) completion(nil, nil);
            return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300 || !response.body) {
            NSString *msg = k93_kosync_friendlyHTTPError(@"pull", response.statusCode);
            strongSelf.lastSyncStatusMessage = msg;
            NSError *err = [NSError errorWithDomain:kK93KoSyncErrorDomain
                                               code:response.statusCode
                                           userInfo:@{NSLocalizedDescriptionKey: msg}];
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
            strongSelf.lastSyncStatusMessage = @"No remote progress saved yet";
            if (completion) completion(nil, nil);
            return;
        }
        K93KoSyncProgress *prog = [[K93KoSyncProgress alloc] init];
        prog.documentHash = docHash;
        prog.progressString = [dict[@"progress"] description] ?: @"";
        prog.percentage = [dict[@"percentage"] doubleValue];
        prog.deviceName = [dict[@"device"] isKindOfClass:[NSString class]] ? dict[@"device"] : @"Remote";
        prog.timestamp = [dict[@"timestamp"] doubleValue];
        strongSelf.lastSyncDate = [NSDate date];
        strongSelf.lastSyncStatusMessage = [NSString stringWithFormat:@"Pulled %.0f%% from %@",
                                            prog.percentage * 100.0, prog.deviceName];
        if (completion) completion(prog, nil);
    }];
}

@end
