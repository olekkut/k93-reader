#import <Foundation/Foundation.h>
#import "K93Database.h"

@class K93StarDictManager;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93DictionaryErrorDomain;

@interface K93DictionaryMeaning : NSObject
@property (nonatomic, copy) NSString *partOfSpeech;
@property (nonatomic, copy) NSArray<NSString *> *definitions;
@property (nonatomic, copy) NSArray<NSString *> *examples;
@end

@interface K93DictionaryEntry : NSObject
@property (nonatomic, copy) NSString *word;
@property (nonatomic, copy) NSString *language; /* @"en", @"pl", @"ru" */
@property (nonatomic, copy) NSString *phonetic;
@property (nonatomic, copy) NSArray<K93DictionaryMeaning *> *meanings;
@property (nonatomic, copy) NSString *source;   /* StarDict bookname, @"dictionaryapi.dev", or @"wiktionary.org" */
@property (nonatomic, assign) BOOL fromCache;
@property (nonatomic, assign) BOOL fromOfflineDict;
@property (nonatomic, copy) NSString *offlineBookName;
@property (nonatomic, assign) double updatedAt;
@end

typedef void (^K93DictionaryCompletionBlock)(K93DictionaryEntry * _Nullable entry, NSError * _Nullable error);

@interface K93DictionaryService : NSObject

+ (instancetype)sharedService;
- (instancetype)initWithDatabase:(K93Database *)database;
- (instancetype)initWithDatabase:(K93Database *)database
                 starDictManager:(nullable K93StarDictManager *)starDictManager;

/* Auto-detects Cyrillic -> @"ru", Polish diacritics -> @"pl", fallback -> @"en". */
+ (NSString *)detectLanguageForWord:(NSString *)word;
+ (NSString *)normalizeWord:(NSString *)word;
+ (NSString *)resolveLanguage:(nullable NSString *)language forWord:(NSString *)word;

/* Returns primary online endpoint URL string for normalized word & resolved language ("en"/"pl"/"ru"). */
+ (NSString *)onlineEndpointURLStringForWord:(NSString *)word language:(nullable NSString *)language;

/* Parses MediaWiki action=query&prop=extracts&explaintext=1 JSON responses (pl.wiktionary.org / ru.wiktionary.org). */
+ (nullable K93DictionaryEntry *)parseMediaWikiExtractJSON:(NSData *)data
                                                      word:(NSString *)word
                                                  language:(NSString *)lang
                                                    source:(NSString *)source;

/*
 * Lookup a word (pass nil or @"auto" for language auto-detection).
 * Tier 1: Instant offline StarDict (K93StarDictManager).
 * Tier 2: SQLite dictionary_cache keyed by (word, lang).
 * Tier 3: Online Mbed TLS DictionaryAPI (EN) / native pl.wiktionary.org / ru.wiktionary.org (stored in SQLite on hit).
 * Respects K93ModuleRegistry ("dictionary" module). Completion runs on main queue.
 */
- (void)lookupWord:(NSString *)word
          language:(nullable NSString *)language
        completion:(K93DictionaryCompletionBlock)completion;

/* Synchronous Tier-1 offline StarDict lookup (returns nil on miss). */
- (nullable K93DictionaryEntry *)offlineStarDictEntryForWord:(NSString *)word
                                                    language:(nullable NSString *)language;

/* Synchronous offline cache-only lookup (returns nil on miss). */
- (nullable K93DictionaryEntry *)cachedEntryForWord:(NSString *)word
                                           language:(nullable NSString *)language;

/* Stores a dictionary entry in SQLite dictionary_cache keyed by (normalizedWord, entry.language). */
- (void)storeEntryInCache:(K93DictionaryEntry *)entry normalizedWord:(NSString *)normWord;

- (BOOL)clearCache;
- (NSInteger)cachedEntryCount;

@end

NS_ASSUME_NONNULL_END
