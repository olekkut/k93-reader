#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93StarDictErrorDomain;
FOUNDATION_EXPORT NSString * const K93StarDictDidChangeNotification;

@interface K93StarDictInfo : NSObject <NSCopying>
@property (nonatomic, copy) NSString *name;          /* .ifo bookname */
@property (nonatomic, copy) NSString *basename;      /* filename stem without extension */
@property (nonatomic, assign) NSUInteger wordcount;
@property (nonatomic, assign) uint64_t diskBytes;    /* total bytes of bundle files on disk */
@property (nonatomic, assign) NSUInteger residentBytes;
@property (nonatomic, assign) BOOL ready;            /* YES when sidecar built & handle openable */
@property (nonatomic, assign) BOOL isDictZip;
@property (nonatomic, assign) BOOL hasSyn;

/* Returns JSON-ready dictionary matching K93Center /api/dicts schema. */
- (NSDictionary<NSString *, id> *)toJSONDictionary;
@end

@interface K93StarDictLookupResult : NSObject
@property (nonatomic, copy) NSString *word;          /* matched headword */
@property (nonatomic, copy) NSString *queryWord;     /* original queried word */
@property (nonatomic, copy) NSString *bookname;      /* StarDict .ifo bookname */
@property (nonatomic, copy) NSString *basename;      /* bundle basename */
@property (nonatomic, copy) NSString *phonetic;      /* IPA/phonetic if present, else @"" */
@property (nonatomic, copy) NSString *definition;    /* clean UTF-8 definition text */
@property (nonatomic, assign) NSInteger matchKind;   /* k93_sd_match_kind_t */
@end

@interface K93StarDictManager : NSObject

+ (instancetype)sharedManager;

/* Custom directory initializer (for self-test or isolated testing). */
- (instancetype)initWithDirectory:(NSString *)directoryPath;

/* Default directory: /var/mobile/Documents/K93Reader/.dicts */
+ (NSString *)defaultDictionariesDirectory;

/* Allowed upload filenames (.ifo, .idx, .idx.gz, .dict, .dict.dz, .syn). */
+ (BOOL)isAllowedDictionaryFilename:(NSString *)filename;

/* Active directory for this manager instance. */
@property (nonatomic, copy, readonly) NSString *dictionariesDirectory;

/*
 * Scans dictionariesDirectory for complete StarDict bundles (.ifo + .idx/.idx.gz + .dict/.dict.dz)
 * and builds missing .k93idx/.k93syn sidecars on a background serial queue.
 * Completion (if provided) runs on main queue.
 */
- (void)reloadDictionariesWithCompletion:(nullable void (^)(NSArray<K93StarDictInfo *> *dicts))completion;
- (void)reloadDictionaries;

/* Synchronous scan + sidecar build (for self-tests and synchronous callers). */
- (NSArray<K93StarDictInfo *> *)reloadDictionariesSync;

/* Snapshot of currently discovered dictionaries (thread-safe). */
- (NSArray<K93StarDictInfo *> *)dictionaries;
- (NSArray<NSDictionary<NSString *, id> *> *)dictionariesJSONArray;

/* Counts & resident memory reporting (for Diagnostics & self-test). */
- (NSUInteger)dictionaryCount;
- (NSUInteger)readyDictionaryCount;
- (NSUInteger)totalResidentBytes;

/*
 * Synchronous Tier-1 offline lookup across all ready dictionaries (lazy-loads stride tables
 * on first lookup). Returns first hit or nil on miss.
 */
- (nullable K93StarDictLookupResult *)lookupWord:(NSString *)word;

/*
 * Language-aware Tier-1 offline lookup:
 * - When preferredLanguage is nil or @"auto", searches all ready dictionaries.
 * - When preferredLanguage is explicit (e.g. @"en", @"pl", @"ru"), prefers dictionaries
 *   matching that language or untagged custom dictionaries, skipping explicitly unrelated pairs.
 */
- (nullable K93StarDictLookupResult *)lookupWord:(NSString *)word
                               preferredLanguage:(nullable NSString *)preferredLanguage;

/*
 * Deletes all files belonging to the given bundle basename (.ifo, .idx, .idx.gz,
 * .dict, .dict.dz, .syn, .k93idx, .k93syn) and refreshes the active list.
 */
- (BOOL)deleteDictionaryWithBasename:(NSString *)basename
                               error:(NSError * _Nullable * _Nullable)error;

/* Closes open C handles to release stride tables (e.g. on memory pressure). */
- (void)releaseResidentTables;

/*
 * Curated open-source WikDict StarDict catalog (en-pl, pl-en, en-ru, ru-en, en-de, de-en, en-fr, en-es).
 * Each entry dictionary contains keys:
 *   @"pair"      : NSString (e.g. @"en-pl")
 *   @"title"     : NSString (e.g. @"English to Polish")
 *   @"url"       : NSString (https://download.wikdict.com/dictionaries/stardict/wikdict-<pair>.zip)
 * wikDictCatalogWithStatus adds @"installed" : @(BOOL).
 */
+ (NSArray<NSDictionary<NSString *, id> *> *)wikDictCatalog;
- (NSArray<NSDictionary<NSString *, id> *> *)wikDictCatalogWithStatus;
+ (nullable NSString *)wikDictURLStringForPair:(NSString *)pair;

/*
 * Live 452-entry WikDict Autoindex (backed by pure C99 K93WikDictIndex <= 16 KB RAM
 * and cached to Library/Caches/wikdict_index.bin with a 24-hour TTL).
 * Each dictionary entry contains:
 *   @"pair", @"src", @"dst", @"title", @"nativeTitle", @"date", @"sizeStr", @"sizeKB", @"url", @"installed"
 */
+ (NSString *)wikDictIndexCachePath;
- (NSUInteger)cachedWikDictIndexCount;
- (NSUInteger)wikDictIndexResidentBytes;
- (NSArray<NSDictionary<NSString *, id> *> *)cachedWikDictAllEntriesWithQuery:(nullable NSString *)query;

/* Fetches live index via Mbed TLS K93HTTPClient (or returns fresh 24h binary cache). Completion runs on main queue. */
- (void)fetchWikDictIndexForceRefresh:(BOOL)forceRefresh
                           completion:(void (^)(NSArray<NSDictionary<NSString *, id> *> *entries,
                                              BOOL fromCache,
                                              NSError * _Nullable error))completion;

/* Synchronous live Mbed TLS fetch + streaming C99 parse + binary cache save (for self-test). Returns entry count or < 0 on error. */
- (NSInteger)fetchWikDictIndexSyncWithError:(NSError * _Nullable * _Nullable)error;

/*
 * Downloads any valid WikDict StarDict zip bundle (xx-yy) via K93HTTPClient (64 KB streaming to temp .zip),
 * extracts allowed StarDict files (.ifo/.idx/.idx.gz/.dict/.dict.dz/.syn) via miniz into
 * dictionariesDirectory, and runs background Stride-64 indexing.
 * progress (optional) and completion run on main queue.
 */
- (void)downloadWikDictPair:(NSString *)pair
                   progress:(nullable void (^)(int64_t bytesReceived, int64_t expectedBytes))progress
                 completion:(void (^)(BOOL success, NSString * _Nullable installedBasename, NSError * _Nullable error))completion;

- (void)downloadWikDictPair:(NSString *)pair
                 completion:(void (^)(BOOL success, NSString * _Nullable installedBasename, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
