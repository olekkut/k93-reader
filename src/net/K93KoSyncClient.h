#import <Foundation/Foundation.h>
#import "runtime/K93SecretStore.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93KoSyncProgress : NSObject
@property (nonatomic, copy) NSString *documentHash;
@property (nonatomic, copy) NSString *progressString;
@property (nonatomic, assign) double percentage; /* 0.0 .. 1.0 */
@property (nonatomic, copy) NSString *deviceName;
@property (nonatomic, assign) double timestamp;
@end

@interface K93KoSyncClient : NSObject

+ (instancetype)sharedClient;

/* Isolated initializer for unit/self-tests (defaults to sharedStore & standardUserDefaults). */
- (instancetype)initWithSecretStore:(nullable K93SecretStore *)secretStore
                       userDefaults:(nullable NSUserDefaults *)userDefaults;

/* Explicit non-destructive migration of legacy NSUserDefaults passwordMD5 into K93SecretStore. */
- (BOOL)migrateLegacyCredentialsIfNeeded;

@property (nonatomic, copy) NSString *serverURL; /* e.g. https://sync.koreader.rocks or http://192.168.1.10:17200 */
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy, readonly) NSString *passwordMD5;
@property (nonatomic, copy, readonly) NSString *deviceId;
@property (nonatomic, readonly, getter=isConfigured) BOOL configured;
@property (nonatomic, copy, readonly, nullable) NSString *lastSyncStatusMessage;
@property (nonatomic, strong, readonly, nullable) NSDate *lastSyncDate;

/* Stores server URL, username, and hashes plainPassword via MD5 (if non-empty) into K93SecretStore. */
- (void)configureServerURL:(NSString *)serverURL
                  username:(NSString *)username
             plainPassword:(nullable NSString *)plainPassword;

/* Clears stored username and password hash (preserves serverURL and deviceId). */
- (void)clearCredentials;

/* Checks server connectivity & credentials via GET /users/auth. Completion runs on main queue. */
- (void)testConnectionWithCompletion:(void (^)(BOOL reachable, NSString *statusMessage))completion;

/* Computes KOReader util.partialMD5 hex digest for a local book file. */
+ (nullable NSString *)partialMD5ForFileAtPath:(NSString *)filePath;

/* Builds JSON-serializable kosync PUT /syncs/progress payload dictionary. */
- (NSDictionary *)buildProgressPayloadForDocumentHash:(NSString *)docHash
                                       progressString:(NSString *)progressString
                                           percentage:(double)percentage;

/* PUT /syncs/progress */
- (void)pushProgressForFileAtPath:(NSString *)filePath
                   progressString:(NSString *)progressString
                       percentage:(double)percentage
                       completion:(void (^)(BOOL success, NSError * _Nullable error))completion;

/* GET /syncs/progress/<partial_md5> */
- (void)pullProgressForFileAtPath:(NSString *)filePath
                       completion:(void (^)(K93KoSyncProgress * _Nullable remote, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
