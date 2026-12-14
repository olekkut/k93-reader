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
 * Deletes all files belonging to the given bundle basename (.ifo, .idx, .idx.gz,
 * .dict, .dict.dz, .syn, .k93idx, .k93syn) and refreshes the active list.
 */
- (BOOL)deleteDictionaryWithBasename:(NSString *)basename
                               error:(NSError * _Nullable * _Nullable)error;

/* Closes open C handles to release stride tables (e.g. on memory pressure). */
- (void)releaseResidentTables;

@end

NS_ASSUME_NONNULL_END
