#import <Foundation/Foundation.h>
#import "K93HTTPClient.h"
#import "K93DiscoverCore.h"
#import "runtime/K93SecretStore.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93OPDSErrorDomain;
FOUNDATION_EXPORT NSString * const K93OPDSUserAgentString;

typedef NS_ENUM(NSInteger, K93DiscoverCategory) {
    K93DiscoverCategoryAll          = 0,
    K93DiscoverCategoryPublicDomain = 1,
    K93DiscoverCategoryAcademic     = 2,
    K93DiscoverCategoryMultilingual = 3,
    K93DiscoverCategoryAudiobooks   = 4,
    K93DiscoverCategoryCustom       = 5
};

@interface K93OPDSLink : NSObject
@property (nonatomic, copy) NSString *href;
@property (nonatomic, copy) NSString *rel;
@property (nonatomic, copy) NSString *mimeType;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *formatBadge;
@property (nonatomic, readonly) BOOL isAcquisition;
@property (nonatomic, readonly) BOOL isNavigation;
@property (nonatomic, readonly) NSString *suggestedExtension;
@end

@interface K93OPDSEntry : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, copy, nullable) NSString *coverURL;
@property (nonatomic, copy, nullable) NSString *downloadURL;
@property (nonatomic, copy) NSString *formatBadge;
@property (nonatomic, copy, nullable) NSString *language;
@property (nonatomic, copy, nullable) NSString *duration;
@property (nonatomic, copy, nullable) NSString *identifier;
@property (nonatomic, copy, nullable) NSString *navigationURL;
@property (nonatomic, assign) BOOL isNavigation;
@property (nonatomic, copy) NSArray<K93OPDSLink *> *links;
- (nullable K93OPDSLink *)primaryAcquisitionLink;
- (nullable K93OPDSLink *)primaryNavigationLink;
- (NSArray<K93OPDSLink *> *)acquisitionLinks;
- (NSArray<NSString *> *)allFormatBadges;
@end

@interface K93OPDSFeed : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *baseURL;
@property (nonatomic, copy) NSArray<K93OPDSEntry *> *entries;
@property (nonatomic, copy, nullable) NSString *nextPageURL;
@property (nonatomic, copy, nullable) NSString *searchTemplateURL;
@property (nonatomic, assign) K93DiscoverSourceFormat detectedFormat;
@property (nonatomic, assign) NSInteger totalResults;
@end

@interface K93OPDSCatalog : NSObject <NSCopying>
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *urlString;
@property (nonatomic, copy, nullable) NSString *searchTemplateURL;
@property (nonatomic, copy) NSString *badgeText;
@property (nonatomic, assign) K93DiscoverCategory category;
@property (nonatomic, assign) BOOL alsoInPublicDomain;
@property (nonatomic, assign) K93DiscoverSourceFormat formatHint;
@property (nonatomic, assign) uint32_t accentColorRGB;
@property (nonatomic, copy, nullable) NSString *languageCode;
@property (nonatomic, assign) BOOL isCustom;
@property (nonatomic, assign) int64_t customFeedId;
@property (nonatomic, copy, nullable) NSString *username;
@property (nonatomic, copy, nullable) NSString *password;
@property (nonatomic, assign) BOOL requiresAuth;
@property (nonatomic, readonly) BOOL hasCredentials;
- (NSDictionary<NSString *, id> *)toDictionaryIncludePassword:(BOOL)includePassword;
@end

@interface K93OPDSClient : NSObject

+ (instancetype)sharedClient;

/* Isolated initializer for unit/self-tests (defaults to sharedStore & standardUserDefaults). */
- (instancetype)initWithSecretStore:(nullable K93SecretStore *)secretStore
                       userDefaults:(nullable NSUserDefaults *)userDefaults;

/* Deterministic K93SecretStore account key for an OPDS catalog URL. */
+ (NSString *)secretAccountForCatalogURL:(NSString *)urlString;

/* Explicit non-destructive migration of any legacy plaintext OPDS passwords in NSUserDefaults
 * into K93SecretStore. Returns count of migrated credentials. */
- (NSUInteger)migrateLegacyCredentialsIfNeeded;

/* Curated v1.0.0 live-verified built-in Discover sources across all categories. */
+ (NSArray<K93OPDSCatalog *> *)curatedDiscoverCatalogs;
+ (NSArray<K93OPDSCatalog *> *)curatedCatalogsForCategory:(K93DiscoverCategory)category;
+ (K93OPDSCatalog *)wikisourceCatalogForLanguage:(NSString *)langCode;
+ (NSArray<NSString *> *)supportedWikisourceLanguages;
+ (NSString *)displayTitleForCategory:(K93DiscoverCategory)category;

/* Core live-verified free public default catalogs (no authentication required). */
+ (NSArray<K93OPDSCatalog *> *)defaultFreeCatalogs;

/* Optional presets such as Standard Ebooks (Patrons Login) and Local Calibre-Web (LAN). */
+ (NSArray<K93OPDSCatalog *> *)optionalPresetCatalogs;

/* Saved user OPDS catalogs persisted in NSUserDefaults. */
- (NSArray<K93OPDSCatalog *> *)savedCatalogs;
- (void)addCatalogWithName:(NSString *)name urlString:(NSString *)urlString;
- (void)addCatalogWithName:(NSString *)name
                 urlString:(NSString *)urlString
                  username:(nullable NSString *)username
                  password:(nullable NSString *)password;
- (BOOL)updateCatalogAtIndex:(NSUInteger)index
                        name:(NSString *)name
                   urlString:(NSString *)urlString
                    username:(nullable NSString *)username
                    password:(nullable NSString *)password;
- (BOOL)updateCredentialsForCatalogAtIndex:(NSUInteger)index
                                  username:(nullable NSString *)username
                                  password:(nullable NSString *)password;
- (BOOL)updateCredentialsForURL:(NSString *)urlString
                       username:(nullable NSString *)username
                       password:(nullable NSString *)password;
- (nullable K93OPDSCatalog *)catalogMatchingURL:(NSString *)urlString;
- (void)removeCatalogAtIndex:(NSUInteger)index;
- (void)resetDefaultCatalogs;

/* Parse any supported catalog payload (OPDS 1.2 XML, OPDS 2.0 JSON, Gutendex, Archive,
 * LibriVox, OpenStax, Wikisource) directly via K93DiscoverCore. */
+ (nullable K93OPDSFeed *)parseFeedData:(NSData *)data
                                baseURL:(NSString *)baseURL
                                  error:(NSError * _Nullable * _Nullable)error;
+ (nullable K93OPDSFeed *)parseFeedData:(NSData *)data
                                baseURL:(NSString *)baseURL
                             formatHint:(K93DiscoverSourceFormat)formatHint
                                  error:(NSError * _Nullable * _Nullable)error;

/* Fetch & parse a remote catalog feed (uses saved host credentials if available). */
- (void)fetchFeedAtURL:(NSString *)urlString
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion;

- (void)fetchFeedAtURL:(NSString *)urlString
              username:(nullable NSString *)username
              password:(nullable NSString *)password
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion;

- (void)fetchFeedAtURL:(NSString *)urlString
            formatHint:(K93DiscoverSourceFormat)formatHint
              username:(nullable NSString *)username
              password:(nullable NSString *)password
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion;

/* Execute a live catalog search via OpenSearch XML, RFC 6570 OPDS 2.0, or direct query template. */
- (void)searchWithTemplateURL:(NSString *)templateURL
                        query:(NSString *)query
                   formatHint:(K93DiscoverSourceFormat)formatHint
                     username:(nullable NSString *)username
                     password:(nullable NSString *)password
                   completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion;

/* Download an acquisition link straight to destination directory with magic-byte validation. */
- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
        intoDirectory:(NSString *)directory
             progress:(nullable K93HTTPProgressBlock)progress
           completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion;

- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
             username:(nullable NSString *)username
             password:(nullable NSString *)password
        intoDirectory:(NSString *)directory
             progress:(nullable K93HTTPProgressBlock)progress
           completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
