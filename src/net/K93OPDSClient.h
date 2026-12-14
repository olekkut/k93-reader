#import <Foundation/Foundation.h>
#import "K93HTTPClient.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93OPDSErrorDomain;

@interface K93OPDSLink : NSObject
@property (nonatomic, copy) NSString *href;
@property (nonatomic, copy) NSString *rel;
@property (nonatomic, copy) NSString *mimeType;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, readonly) BOOL isAcquisition;
@property (nonatomic, readonly) BOOL isNavigation;
@property (nonatomic, readonly) NSString *suggestedExtension;
@end

@interface K93OPDSEntry : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, copy) NSArray<K93OPDSLink *> *links;
- (nullable K93OPDSLink *)primaryAcquisitionLink;
- (nullable K93OPDSLink *)primaryNavigationLink;
@end

@interface K93OPDSFeed : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *baseURL;
@property (nonatomic, copy) NSArray<K93OPDSEntry *> *entries;
@property (nonatomic, copy, nullable) NSString *nextPageURL;
@end

@interface K93OPDSCatalog : NSObject <NSCopying>
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *urlString;
@property (nonatomic, copy, nullable) NSString *username;
@property (nonatomic, copy, nullable) NSString *password;
@property (nonatomic, assign) BOOL requiresAuth;
@property (nonatomic, readonly) BOOL hasCredentials;
- (NSDictionary<NSString *, id> *)toDictionaryIncludePassword:(BOOL)includePassword;
@end

@interface K93OPDSClient : NSObject

+ (instancetype)sharedClient;

/* Live-verified free public OPDS 1.2 default catalogs (no authentication required). */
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

/* Parse OPDS 1.2 Atom XML data directly (useful for testing & offline parsing). */
+ (nullable K93OPDSFeed *)parseFeedData:(NSData *)xmlData
                                baseURL:(NSString *)baseURL
                                  error:(NSError * _Nullable * _Nullable)error;

/* Fetch & parse a remote OPDS feed (uses saved host credentials if available). */
- (void)fetchFeedAtURL:(NSString *)urlString
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion;

/* Fetch & parse a remote OPDS feed with explicit HTTP Basic Auth credentials. */
- (void)fetchFeedAtURL:(NSString *)urlString
              username:(nullable NSString *)username
              password:(nullable NSString *)password
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion;

/* Download an acquisition link straight to destination directory with sanitized filename. */
- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
        intoDirectory:(NSString *)directory
             progress:(nullable K93HTTPProgressBlock)progress
           completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion;

/* Download an acquisition link with explicit HTTP Basic Auth credentials. */
- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
             username:(nullable NSString *)username
             password:(nullable NSString *)password
        intoDirectory:(NSString *)directory
             progress:(nullable K93HTTPProgressBlock)progress
           completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
