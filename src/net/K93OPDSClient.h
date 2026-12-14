#import <Foundation/Foundation.h>
#import "K93HTTPClient.h"

NS_ASSUME_NONNULL_BEGIN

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

@interface K93OPDSCatalog : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *urlString;
@end

@interface K93OPDSClient : NSObject

+ (instancetype)sharedClient;

/* Saved user OPDS catalogs persisted in NSUserDefaults. */
- (NSArray<K93OPDSCatalog *> *)savedCatalogs;
- (void)addCatalogWithName:(NSString *)name urlString:(NSString *)urlString;
- (void)removeCatalogAtIndex:(NSUInteger)index;

/* Parse OPDS 1.2 Atom XML data directly (useful for testing & offline parsing). */
+ (nullable K93OPDSFeed *)parseFeedData:(NSData *)xmlData
                                baseURL:(NSString *)baseURL
                                  error:(NSError * _Nullable * _Nullable)error;

/* Fetch & parse a remote OPDS feed. */
- (void)fetchFeedAtURL:(NSString *)urlString
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion;

/* Download an acquisition link straight to destination directory with sanitized filename. */
- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
        intoDirectory:(NSString *)directory
             progress:(nullable K93HTTPProgressBlock)progress
           completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
