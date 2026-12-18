#import "K93KoSyncClient.h"
#import "K93HTTPClient.h"
#import "K93SecretKeyHelper.h"
#import "../engines/K93PartialMD5.h"
#import "../core/K93ReaderTelemetry.h"
#import <QuartzCore/QuartzCore.h>

static NSString * const kK93KoSyncServerKey     = @"K93KoSyncServerURL";
static NSString * const kK93KoSyncUserKey       = @"K93KoSyncUsername";
static NSString * const kK93KoSyncPassMD5Key    = @"K93KoSyncPasswordMD5";
static NSString * const kK93KoSyncDeviceIDKey   = @"K93KoSyncDeviceID";
static NSString * const kK93KoSyncErrorDomain   = @"org.olekkut.k93reader.kosync";
static NSString * const kK93KoSyncSecretService = @K93_SECRET_SVC_KOSYNC;
static NSString * const kK93KoSyncSecretAccount = @K93_SECRET_ACCT_KOSYNC;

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
@property (nonatomic, strong) K93SecretStore *secretStore;
@property (nonatomic, strong) NSUserDefaults *userDefaults;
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
        shared = [[K93KoSyncClient alloc] initWithSecretStore:[K93SecretStore sharedStore]
                                                 userDefaults:[NSUserDefaults standardUserDefaults]];
    });
    return shared;
}

- (instancetype)init {
    return [self initWithSecretStore:[K93SecretStore sharedStore]
                        userDefaults:[NSUserDefaults standardUserDefaults]];
}

- (instancetype)initWithSecretStore:(nullable K93SecretStore *)secretStore
                       userDefaults:(nullable NSUserDefaults *)userDefaults {
    self = [super init];
    if (self) {
        _secretStore = secretStore ?: [K93SecretStore sharedStore];
        _userDefaults = userDefaults ?: [NSUserDefaults standardUserDefaults];

        NSUserDefaults *ud = _userDefaults;
        _serverURL = [ud stringForKey:kK93KoSyncServerKey] ?: @"https://sync.koreader.rocks";
        _username = [ud stringForKey:kK93KoSyncUserKey] ?: @"";
        _passwordMD5 = @"";

        NSString *devId = [ud stringForKey:kK93KoSyncDeviceIDKey];
        if (devId.length == 0) {
            devId = [[NSUUID UUID] UUIDString];
            [ud setObject:devId forKey:kK93KoSyncDeviceIDKey];
            [ud synchronize];
        }
        _deviceId = devId;

        [self migrateLegacyCredentialsIfNeeded];
    }
    return self;
}

- (BOOL)migrateLegacyCredentialsIfNeeded {
    NSUserDefaults *ud = self.userDefaults;
    NSString *legacyMD5 = [ud stringForKey:kK93KoSyncPassMD5Key];
    BOOL didMigrate = NO;
    NSError *err = nil;
    NSString *resolved = [self.secretStore resolveOrMigratePlaintextSecret:legacyMD5
                                                                forAccount:kK93KoSyncSecretAccount
                                                                   service:kK93KoSyncSecretService
                                                                didMigrate:&didMigrate
                                                                     error:&err];
    if (resolved.length > 0) {
        self.passwordMD5 = resolved;
        [K93ReaderTelemetry registerSensitiveValue:resolved];
    } else if (legacyMD5.length > 0) {
        self.passwordMD5 = legacyMD5;
        [K93ReaderTelemetry registerSensitiveValue:legacyMD5];
    } else {
        self.passwordMD5 = @"";
    }

    if (didMigrate && !err && legacyMD5.length > 0) {
        [ud removeObjectForKey:kK93KoSyncPassMD5Key];
        [ud synchronize];
        [[K93ReaderTelemetry recorder] logLevel:K93_TELEMETRY_LEVEL_INFO
                                       category:K93_TELEMETRY_CAT_AUTH
                                      subsystem:@"kosync"
                                          event:@"secret_migration"
                                        message:@"Migrated KOReader sync auth hash to K93SecretStore"
                                         fields:@{@"migrated": @YES}];
        return YES;
    }
    return NO;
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
        [K93ReaderTelemetry registerSensitiveValue:plainPassword];
        NSData *pwData = [plainPassword dataUsingEncoding:NSUTF8StringEncoding];
        char hex[K93_MD5_HEX_LEN + 1];
        k93_md5_hex((const uint8_t *)pwData.bytes, pwData.length, hex);
        self.passwordMD5 = [NSString stringWithUTF8String:hex];
    }

    NSUserDefaults *ud = self.userDefaults;
    [ud setObject:self.serverURL forKey:kK93KoSyncServerKey];
    [ud setObject:self.username forKey:kK93KoSyncUserKey];

    if (self.passwordMD5.length > 0) {
        [K93ReaderTelemetry registerSensitiveValue:self.passwordMD5];
        NSError *secErr = nil;
        BOOL savedSecure = [self.secretStore setString:self.passwordMD5
                                            forAccount:kK93KoSyncSecretAccount
                                               service:kK93KoSyncSecretService
                                                 error:&secErr];
        if (savedSecure) {
            [ud removeObjectForKey:kK93KoSyncPassMD5Key];
        } else {
            /* Non-destructive fallback only if secret store failed unexpectedly */
            [ud setObject:self.passwordMD5 forKey:kK93KoSyncPassMD5Key];
        }
    } else {
        [self.secretStore deleteSecretForAccount:kK93KoSyncSecretAccount
                                         service:kK93KoSyncSecretService
                                           error:nil];
        [ud removeObjectForKey:kK93KoSyncPassMD5Key];
    }
    [ud synchronize];
}

- (void)clearCredentials {
    self.username = @"";
    self.passwordMD5 = @"";
    self.lastSyncStatusMessage = nil;
    [self.secretStore deleteSecretForAccount:kK93KoSyncSecretAccount
                                     service:kK93KoSyncSecretService
                                       error:nil];
    NSUserDefaults *ud = self.userDefaults;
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
    NSString *serverSnap = [self.serverURL copy];
    double t0 = CACurrentMediaTime();
    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:url
                                            headers:[self authHeaders]
                                               body:nil
                                         completion:^(K93HTTPResponse *response) {
        double ms = (CACurrentMediaTime() - t0) * 1000.0;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (response.error) {
            NSString *msg = response.error.localizedDescription ?: @"Unable to reach KOReader Sync server.";
            strongSelf.lastSyncStatusMessage = msg;
            [K93ReaderTelemetry recordKoSyncOperation:@"auth_test"
                                            serverURL:serverSnap
                                           statusCode:response.statusCode
                                           durationMs:ms
                                              success:NO
                                               detail:msg];
            if (completion) completion(NO, msg);
            return;
        }
        if (response.statusCode >= 200 && response.statusCode < 300) {
            NSString *msg = [NSString stringWithFormat:@"Authenticated as %@ (%@)",
                             strongSelf.username ?: @"", [K93HTTPClient tlsBackendDescription]];
            strongSelf.lastSyncStatusMessage = msg;
            strongSelf.lastSyncDate = [NSDate date];
            [K93ReaderTelemetry recordKoSyncOperation:@"auth_test"
                                            serverURL:serverSnap
                                           statusCode:response.statusCode
                                           durationMs:ms
                                              success:YES
                                               detail:@"KOReader sync authenticated"];
            if (completion) completion(YES, msg);
        } else {
            NSString *msg = k93_kosync_friendlyHTTPError(@"auth", response.statusCode);
            strongSelf.lastSyncStatusMessage = msg;
            [K93ReaderTelemetry recordKoSyncOperation:@"auth_test"
                                            serverURL:serverSnap
                                           statusCode:response.statusCode
                                           durationMs:ms
                                              success:NO
                                               detail:msg];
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
    double clamped = isfinite(percentage) ? percentage : 0.0;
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
    NSString *serverSnap = [self.serverURL copy];
    double t0 = CACurrentMediaTime();
    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] requestWithMethod:@"PUT"
                                          urlString:url
                                            headers:[self authHeaders]
                                               body:body
                                         completion:^(K93HTTPResponse *response) {
        double ms = (CACurrentMediaTime() - t0) * 1000.0;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (response.error) {
            strongSelf.lastSyncStatusMessage = response.error.localizedDescription;
            [K93ReaderTelemetry recordKoSyncOperation:@"push_progress"
                                            serverURL:serverSnap
                                           statusCode:response.statusCode
                                           durationMs:ms
                                              success:NO
                                               detail:response.error.localizedDescription];
            if (completion) completion(NO, response.error);
            return;
        }
        if (response.statusCode >= 200 && response.statusCode < 300) {
            strongSelf.lastSyncDate = [NSDate date];
            strongSelf.lastSyncStatusMessage = [NSString stringWithFormat:@"Pushed %.0f%% progress", percentage * 100.0];
            [K93ReaderTelemetry recordKoSyncOperation:@"push_progress"
                                            serverURL:serverSnap
                                           statusCode:response.statusCode
                                           durationMs:ms
                                              success:YES
                                               detail:strongSelf.lastSyncStatusMessage];
            if (completion) completion(YES, nil);
        } else {
            NSString *msg = k93_kosync_friendlyHTTPError(@"push", response.statusCode);
            strongSelf.lastSyncStatusMessage = msg;
            [K93ReaderTelemetry recordKoSyncOperation:@"push_progress"
                                            serverURL:serverSnap
                                           statusCode:response.statusCode
                                           durationMs:ms
                                              success:NO
                                               detail:msg];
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
    NSString *serverSnap = [self.serverURL copy];
    double t0 = CACurrentMediaTime();
    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:url
                                            headers:[self authHeaders]
                                               body:nil
                                         completion:^(K93HTTPResponse *response) {
        double ms = (CACurrentMediaTime() - t0) * 1000.0;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (response.error) {
            strongSelf.lastSyncStatusMessage = response.error.localizedDescription;
            [K93ReaderTelemetry recordKoSyncOperation:@"pull_progress"
                                            serverURL:serverSnap
                                           statusCode:response.statusCode
                                           durationMs:ms
                                              success:NO
                                               detail:response.error.localizedDescription];
            if (completion) completion(nil, response.error);
            return;
        }
        if (response.statusCode == 404) {
            strongSelf.lastSyncStatusMessage = @"No remote progress saved yet";
            [K93ReaderTelemetry recordKoSyncOperation:@"pull_progress"
                                            serverURL:serverSnap
                                           statusCode:404
                                           durationMs:ms
                                              success:YES
                                               detail:@"No remote progress saved yet"];
            if (completion) completion(nil, nil);
            return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300 || !response.body) {
            NSString *msg = k93_kosync_friendlyHTTPError(@"pull", response.statusCode);
            strongSelf.lastSyncStatusMessage = msg;
            [K93ReaderTelemetry recordKoSyncOperation:@"pull_progress"
                                            serverURL:serverSnap
                                           statusCode:response.statusCode
                                           durationMs:ms
                                              success:NO
                                               detail:msg];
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
        id rawPct = dict[@"percentage"];
        id rawProg = dict[@"progress"];
        if ((!rawPct || rawPct == [NSNull null]) && (!rawProg || rawProg == [NSNull null])) {
            strongSelf.lastSyncStatusMessage = @"No remote progress saved yet";
            if (completion) completion(nil, nil);
            return;
        }
        K93KoSyncProgress *prog = [[K93KoSyncProgress alloc] init];
        prog.documentHash = docHash;
        if ([rawProg isKindOfClass:[NSString class]]) {
            prog.progressString = (NSString *)rawProg;
        } else if ([rawProg isKindOfClass:[NSNumber class]]) {
            prog.progressString = [(NSNumber *)rawProg stringValue];
        } else {
            prog.progressString = @"";
        }
        double pctVal = 0.0;
        if ([rawPct isKindOfClass:[NSNumber class]] || [rawPct isKindOfClass:[NSString class]]) {
            pctVal = [rawPct doubleValue];
            if (!isfinite(pctVal)) pctVal = 0.0;
            pctVal = fmax(0.0, fmin(1.0, pctVal));
        }
        prog.percentage = pctVal;
        prog.deviceName = [dict[@"device"] isKindOfClass:[NSString class]] ? dict[@"device"] : @"Remote";
        id rawTS = dict[@"timestamp"];
        double tsVal = 0.0;
        if ([rawTS isKindOfClass:[NSNumber class]] || [rawTS isKindOfClass:[NSString class]]) {
            tsVal = [rawTS doubleValue];
            if (!isfinite(tsVal) || tsVal < 0.0) tsVal = 0.0;
        }
        prog.timestamp = tsVal;
        strongSelf.lastSyncDate = [NSDate date];
        strongSelf.lastSyncStatusMessage = [NSString stringWithFormat:@"Pulled %.0f%% from %@",
                                            prog.percentage * 100.0, prog.deviceName];
        [K93ReaderTelemetry recordKoSyncOperation:@"pull_progress"
                                        serverURL:serverSnap
                                       statusCode:response.statusCode
                                       durationMs:ms
                                          success:YES
                                           detail:strongSelf.lastSyncStatusMessage];
        if (completion) completion(prog, nil);
    }];
}

@end
