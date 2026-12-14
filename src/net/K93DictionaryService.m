#import "K93DictionaryService.h"
#import "K93HTTPClient.h"
#import "../core/K93ModuleRegistry.h"
#import "../engines/K93StarDictManager.h"

NSString * const K93DictionaryErrorDomain = @"org.olekkut.k93reader.dictionary";

@implementation K93DictionaryMeaning
@end

@implementation K93DictionaryEntry
@end

@interface K93DictionaryService ()
@property (nonatomic, strong) K93Database *database;
@property (nonatomic, strong) K93StarDictManager *starDictManager;
@end

@implementation K93DictionaryService

+ (instancetype)sharedService {
    static K93DictionaryService *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93DictionaryService alloc] initWithDatabase:[K93Database sharedDatabase]
                                                starDictManager:[K93StarDictManager sharedManager]];
    });
    return shared;
}

- (instancetype)initWithDatabase:(K93Database *)database {
    return [self initWithDatabase:database starDictManager:[K93StarDictManager sharedManager]];
}

- (instancetype)initWithDatabase:(K93Database *)database
                 starDictManager:(nullable K93StarDictManager *)starDictManager {
    self = [super init];
    if (self) {
        _database = database ?: [K93Database sharedDatabase];
        _starDictManager = starDictManager ?: [K93StarDictManager sharedManager];
    }
    return self;
}

+ (NSString *)normalizeWord:(NSString *)word {
    if (word.length == 0) return @"";
    NSMutableCharacterSet *trimSet = [[NSCharacterSet whitespaceAndNewlineCharacterSet] mutableCopy];
    [trimSet formUnionWithCharacterSet:[NSCharacterSet punctuationCharacterSet]];
    [trimSet formUnionWithCharacterSet:[NSCharacterSet symbolCharacterSet]];
    NSString *trimmed = [word stringByTrimmingCharactersInSet:trimSet];
    /* If phrase has multiple whitespace-separated tokens, keep trimmed lowercase phrase */
    return trimmed.lowercaseString ?: @"";
}

+ (BOOL)isPolishDiacritic:(unichar)ch {
    switch (ch) {
        case 0x0104: case 0x0105: /* A/a ogonek */
        case 0x0106: case 0x0107: /* C/c acute */
        case 0x0118: case 0x0119: /* E/e ogonek */
        case 0x0141: case 0x0142: /* L/l stroke */
        case 0x0143: case 0x0144: /* N/n acute */
        case 0x00D3: case 0x00F3: /* O/o acute */
        case 0x015A: case 0x015B: /* S/s acute */
        case 0x0179: case 0x017A: /* Z/z acute */
        case 0x017B: case 0x017C: /* Z/z dot above */
            return YES;
        default:
            return NO;
    }
}

+ (NSString *)detectLanguageForWord:(NSString *)word {
    if (word.length == 0) return @"en";
    NSUInteger len = word.length;
    BOOL sawPolish = NO;
    for (NSUInteger i = 0; i < len; i++) {
        unichar ch = [word characterAtIndex:i];
        if ((ch >= 0x0400 && ch <= 0x04FF) || (ch >= 0x0500 && ch <= 0x052F)) {
            return @"ru";
        }
        if ([self isPolishDiacritic:ch]) {
            sawPolish = YES;
        }
    }
    return sawPolish ? @"pl" : @"en";
}

+ (NSString *)resolveLanguage:(nullable NSString *)language forWord:(NSString *)word {
    NSString *l = [language stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if (l.length == 0 || [l isEqualToString:@"auto"]) {
        return [self detectLanguageForWord:word];
    }
    if (l.length > 8) {
        l = [l substringToIndex:8];
    }
    return l;
}

#pragma mark - HTML Stripping & Entity Decoding (for Wiktionary REST responses)

static NSString *k93_dict_stripHTML(NSString *raw) {
    if (raw.length == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:raw.length];
    BOOL inTag = NO;
    NSUInteger len = raw.length;
    for (NSUInteger i = 0; i < len; i++) {
        unichar ch = [raw characterAtIndex:i];
        if (ch == '<') {
            inTag = YES;
            continue;
        }
        if (ch == '>') {
            inTag = NO;
            continue;
        }
        if (!inTag) {
            [out appendFormat:@"%C", ch];
        }
    }

    NSString *s = out;
    s = [s stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    s = [s stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"];
    s = [s stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"];
    s = [s stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
    s = [s stringByReplacingOccurrencesOfString:@"&#39;" withString:@"'"];
    s = [s stringByReplacingOccurrencesOfString:@"&apos;" withString:@"'"];

    /* Collapse consecutive whitespace */
    NSMutableString *collapsed = [NSMutableString stringWithCapacity:s.length];
    BOOL prevSpace = NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar ch = [s characterAtIndex:i];
        BOOL isWS = (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r');
        if (isWS) {
            if (!prevSpace && collapsed.length > 0) {
                [collapsed appendString:@" "];
                prevSpace = YES;
            }
        } else {
            [collapsed appendFormat:@"%C", ch];
            prevSpace = NO;
        }
    }
    return [collapsed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

#pragma mark - JSON Serialization for SQLite Cache

+ (NSString *)serializeMeaningsToJSON:(NSArray<K93DictionaryMeaning *> *)meanings {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:meanings.count];
    for (K93DictionaryMeaning *m in meanings) {
        [arr addObject:@{
            @"partOfSpeech": m.partOfSpeech ?: @"",
            @"definitions": m.definitions ?: @[],
            @"examples": m.examples ?: @[]
        }];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
    if (data.length == 0) return @"[]";
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"[]";
}

+ (NSArray<K93DictionaryMeaning *> *)deserializeMeaningsFromJSON:(NSString *)json {
    if (json.length == 0) return @[];
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length == 0) return @[];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSArray class]]) return @[];

    NSMutableArray<K93DictionaryMeaning *> *result = [NSMutableArray array];
    for (id item in (NSArray *)obj) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = (NSDictionary *)item;
        K93DictionaryMeaning *m = [[K93DictionaryMeaning alloc] init];
        m.partOfSpeech = [d[@"partOfSpeech"] isKindOfClass:[NSString class]] ? d[@"partOfSpeech"] : @"";
        NSMutableArray<NSString *> *defs = [NSMutableArray array];
        if ([d[@"definitions"] isKindOfClass:[NSArray class]]) {
            for (id s in (NSArray *)d[@"definitions"]) {
                if ([s isKindOfClass:[NSString class]] && [(NSString *)s length] > 0) {
                    [defs addObject:s];
                }
            }
        }
        NSMutableArray<NSString *> *exs = [NSMutableArray array];
        if ([d[@"examples"] isKindOfClass:[NSArray class]]) {
            for (id s in (NSArray *)d[@"examples"]) {
                if ([s isKindOfClass:[NSString class]] && [(NSString *)s length] > 0) {
                    [exs addObject:s];
                }
            }
        }
        m.definitions = defs;
        m.examples = exs;
        if (defs.count > 0) {
            [result addObject:m];
        }
    }
    return result;
}

#pragma mark - Remote JSON Parsers

+ (nullable K93DictionaryEntry *)parseDictionaryAPIJSON:(NSData *)data
                                                   word:(NSString *)word
                                               language:(NSString *)lang {
    if (data.length == 0) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSArray class]] || [(NSArray *)obj count] == 0) {
        return nil;
    }

    NSString *resolvedWord = word;
    NSString *phonetic = @"";
    NSMutableArray<K93DictionaryMeaning *> *meanings = [NSMutableArray array];

    for (id entryObj in (NSArray *)obj) {
        if (![entryObj isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = (NSDictionary *)entryObj;
        if ([dict[@"word"] isKindOfClass:[NSString class]] && [(NSString *)dict[@"word"] length] > 0) {
            resolvedWord = dict[@"word"];
        }
        if (phonetic.length == 0 && [dict[@"phonetic"] isKindOfClass:[NSString class]]) {
            phonetic = dict[@"phonetic"];
        }
        if (phonetic.length == 0 && [dict[@"phonetics"] isKindOfClass:[NSArray class]]) {
            for (id pObj in (NSArray *)dict[@"phonetics"]) {
                if ([pObj isKindOfClass:[NSDictionary class]]) {
                    NSString *t = pObj[@"text"];
                    if ([t isKindOfClass:[NSString class]] && t.length > 0) {
                        phonetic = t;
                        break;
                    }
                }
            }
        }
        if ([dict[@"meanings"] isKindOfClass:[NSArray class]]) {
            for (id mObj in (NSArray *)dict[@"meanings"]) {
                if (![mObj isKindOfClass:[NSDictionary class]]) continue;
                NSDictionary *mDict = (NSDictionary *)mObj;
                NSString *pos = [mDict[@"partOfSpeech"] isKindOfClass:[NSString class]] ? mDict[@"partOfSpeech"] : @"";
                NSMutableArray<NSString *> *defs = [NSMutableArray array];
                NSMutableArray<NSString *> *exs = [NSMutableArray array];

                if ([mDict[@"definitions"] isKindOfClass:[NSArray class]]) {
                    for (id dObj in (NSArray *)mDict[@"definitions"]) {
                        if (![dObj isKindOfClass:[NSDictionary class]]) continue;
                        NSString *defText = dObj[@"definition"];
                        if ([defText isKindOfClass:[NSString class]] && defText.length > 0) {
                            [defs addObject:defText];
                        }
                        NSString *exText = dObj[@"example"];
                        if ([exText isKindOfClass:[NSString class]] && exText.length > 0) {
                            [exs addObject:exText];
                        }
                        if (defs.count >= 6) break;
                    }
                }
                if (defs.count > 0) {
                    K93DictionaryMeaning *meaning = [[K93DictionaryMeaning alloc] init];
                    meaning.partOfSpeech = pos;
                    meaning.definitions = defs;
                    meaning.examples = exs;
                    [meanings addObject:meaning];
                }
            }
        }
    }

    if (meanings.count == 0) return nil;

    K93DictionaryEntry *entry = [[K93DictionaryEntry alloc] init];
    entry.word = resolvedWord;
    entry.language = lang;
    entry.phonetic = phonetic ?: @"";
    entry.meanings = meanings;
    entry.source = @"dictionaryapi.dev";
    entry.fromCache = NO;
    entry.fromOfflineDict = NO;
    entry.offlineBookName = @"";
    entry.updatedAt = [[NSDate date] timeIntervalSince1970];
    return entry;
}

+ (nullable K93DictionaryEntry *)parseWiktionaryJSON:(NSData *)data
                                                word:(NSString *)word
                                            language:(NSString *)lang {
    if (data.length == 0) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *root = (NSDictionary *)obj;

    NSArray *sections = nil;
    if ([root[lang] isKindOfClass:[NSArray class]]) {
        sections = root[lang];
    } else if ([root[@"other"] isKindOfClass:[NSArray class]]) {
        sections = root[@"other"];
    } else {
        for (NSString *k in root) {
            if ([root[k] isKindOfClass:[NSArray class]] && [(NSArray *)root[k] count] > 0) {
                sections = root[k];
                break;
            }
        }
    }
    if (!sections || sections.count == 0) return nil;

    NSMutableArray<K93DictionaryMeaning *> *meanings = [NSMutableArray array];
    for (id secObj in sections) {
        if (![secObj isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *sec = (NSDictionary *)secObj;
        NSString *pos = [sec[@"partOfSpeech"] isKindOfClass:[NSString class]] ? sec[@"partOfSpeech"] : @"";
        NSString *secLang = [sec[@"language"] isKindOfClass:[NSString class]] ? sec[@"language"] : @"";
        if (secLang.length > 0 && pos.length > 0 && ![lang isEqualToString:@"en"]) {
            pos = [NSString stringWithFormat:@"%@ (%@)", pos, secLang];
        }

        NSMutableArray<NSString *> *defs = [NSMutableArray array];
        NSMutableArray<NSString *> *exs = [NSMutableArray array];
        if ([sec[@"definitions"] isKindOfClass:[NSArray class]]) {
            for (id dObj in (NSArray *)sec[@"definitions"]) {
                if (![dObj isKindOfClass:[NSDictionary class]]) continue;
                NSString *rawDef = dObj[@"definition"];
                if ([rawDef isKindOfClass:[NSString class]]) {
                    NSString *cleanDef = k93_dict_stripHTML(rawDef);
                    if (cleanDef.length > 0) {
                        [defs addObject:cleanDef];
                    }
                }
                if ([dObj[@"examples"] isKindOfClass:[NSArray class]]) {
                    for (id exObj in (NSArray *)dObj[@"examples"]) {
                        if ([exObj isKindOfClass:[NSString class]]) {
                            NSString *cleanEx = k93_dict_stripHTML(exObj);
                            if (cleanEx.length > 0) {
                                [exs addObject:cleanEx];
                            }
                        }
                        if (exs.count >= 3) break;
                    }
                }
                if (defs.count >= 6) break;
            }
        }
        if (defs.count > 0) {
            K93DictionaryMeaning *m = [[K93DictionaryMeaning alloc] init];
            m.partOfSpeech = pos;
            m.definitions = defs;
            m.examples = exs;
            [meanings addObject:m];
        }
    }

    if (meanings.count == 0) return nil;

    K93DictionaryEntry *entry = [[K93DictionaryEntry alloc] init];
    entry.word = word;
    entry.language = lang;
    entry.phonetic = @"";
    entry.meanings = meanings;
    entry.source = @"wiktionary.org";
    entry.fromCache = NO;
    entry.fromOfflineDict = NO;
    entry.offlineBookName = @"";
    entry.updatedAt = [[NSDate date] timeIntervalSince1970];
    return entry;
}

#pragma mark - Tier-1 Offline StarDict & Tier-2 Cache Operations

+ (NSString *)trimWordPreservingCase:(NSString *)word {
    if (word.length == 0) return @"";
    NSMutableCharacterSet *trimSet = [[NSCharacterSet whitespaceAndNewlineCharacterSet] mutableCopy];
    [trimSet formUnionWithCharacterSet:[NSCharacterSet punctuationCharacterSet]];
    [trimSet formUnionWithCharacterSet:[NSCharacterSet symbolCharacterSet]];
    return [word stringByTrimmingCharactersInSet:trimSet] ?: @"";
}

- (nullable K93DictionaryEntry *)offlineStarDictEntryForWord:(NSString *)word
                                                    language:(nullable NSString *)language {
    if (!self.starDictManager) return nil;
    NSString *trimmed = [K93DictionaryService trimWordPreservingCase:word];
    if (trimmed.length == 0) return nil;

    K93StarDictLookupResult *sdRes = [self.starDictManager lookupWord:trimmed];
    if (!sdRes) {
        NSString *norm = [K93DictionaryService normalizeWord:word];
        if (norm.length > 0 && ![norm isEqualToString:trimmed]) {
            sdRes = [self.starDictManager lookupWord:norm];
        }
    }
    if (!sdRes || sdRes.definition.length == 0) return nil;

    NSMutableArray<NSString *> *defs = [NSMutableArray array];
    NSArray<NSString *> *lines = [sdRes.definition componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *line in lines) {
        NSString *clean = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (clean.length > 0) {
            [defs addObject:clean];
        }
    }
    if (defs.count == 0) {
        [defs addObject:sdRes.definition];
    }

    K93DictionaryMeaning *meaning = [[K93DictionaryMeaning alloc] init];
    meaning.partOfSpeech = sdRes.bookname.length > 0 ? sdRes.bookname : @"Offline Dictionary";
    meaning.definitions = defs;
    meaning.examples = @[];

    NSString *matchedWord = sdRes.word.length > 0 ? sdRes.word : trimmed;
    NSString *resolvedLang = [K93DictionaryService resolveLanguage:language forWord:matchedWord];

    K93DictionaryEntry *entry = [[K93DictionaryEntry alloc] init];
    entry.word = matchedWord;
    entry.language = resolvedLang;
    entry.phonetic = sdRes.phonetic ?: @"";
    entry.meanings = @[meaning];
    entry.source = sdRes.bookname.length > 0 ? sdRes.bookname : @"StarDict";
    entry.fromCache = NO;
    entry.fromOfflineDict = YES;
    entry.offlineBookName = sdRes.bookname.length > 0 ? sdRes.bookname : @"StarDict";
    entry.updatedAt = [[NSDate date] timeIntervalSince1970];
    return entry;
}

- (nullable K93DictionaryEntry *)cachedEntryForWord:(NSString *)word
                                           language:(nullable NSString *)language {
    NSString *norm = [K93DictionaryService normalizeWord:word];
    if (norm.length == 0) return nil;
    NSString *resolvedLang = [K93DictionaryService resolveLanguage:language forWord:norm];
    K93DictionaryCacheRecord *rec = [self.database dictionaryCacheForWord:norm lang:resolvedLang];
    if (!rec) return nil;

    NSArray<K93DictionaryMeaning *> *meanings = [K93DictionaryService deserializeMeaningsFromJSON:rec.definitionsJSON];
    if (meanings.count == 0) return nil;

    K93DictionaryEntry *entry = [[K93DictionaryEntry alloc] init];
    entry.word = rec.word;
    entry.language = rec.lang;
    entry.phonetic = rec.phonetic ?: @"";
    entry.meanings = meanings;
    entry.source = rec.source ?: @"cache";
    entry.fromCache = YES;
    entry.fromOfflineDict = NO;
    entry.offlineBookName = @"";
    entry.updatedAt = rec.updatedAt;
    return entry;
}

- (void)storeEntryInCache:(K93DictionaryEntry *)entry normalizedWord:(NSString *)normWord {
    if (!entry || normWord.length == 0 || entry.language.length == 0) return;
    K93DictionaryCacheRecord *rec = [[K93DictionaryCacheRecord alloc] init];
    rec.word = normWord;
    rec.lang = entry.language;
    rec.phonetic = entry.phonetic ?: @"";
    rec.definitionsJSON = [K93DictionaryService serializeMeaningsToJSON:entry.meanings];
    rec.source = entry.source ?: @"";
    rec.updatedAt = entry.updatedAt > 0.0 ? entry.updatedAt : [[NSDate date] timeIntervalSince1970];
    [self.database upsertDictionaryCache:rec];
}

- (BOOL)clearCache {
    return [self.database clearDictionaryCache];
}

- (NSInteger)cachedEntryCount {
    return [self.database dictionaryCacheCount];
}

#pragma mark - Lookup Pipeline

- (void)fetchWiktionaryWord:(NSString *)normWord
                encodedWord:(NSString *)encodedWord
                   language:(NSString *)lang
                 completion:(K93DictionaryCompletionBlock)completion {
    /*
     * Wikimedia REST /api/rest_v1/page/definition/<word> is hosted on en.wiktionary.org
     * with multilingual language keys (en, pl, ru, etc.), whereas pl/ru subdomains return HTTP 501.
     */
    NSString *urlStr = [NSString stringWithFormat:@"https://en.wiktionary.org/api/rest_v1/page/definition/%@", encodedWord];
    NSDictionary *headers = @{@"Accept": @"application/json"};
    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:urlStr
                                            headers:headers
                                               body:nil
                                         completion:^(K93HTTPResponse *response) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (response.error) {
            if (completion) completion(nil, response.error);
            return;
        }
        if (response.statusCode == 404) {
            NSError *notFound = [NSError errorWithDomain:K93DictionaryErrorDomain
                                                    code:404
                                                userInfo:@{NSLocalizedDescriptionKey:
                                                               [NSString stringWithFormat:@"No definition found for \"%@\".", normWord]}];
            if (completion) completion(nil, notFound);
            return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
            NSError *httpErr = [NSError errorWithDomain:K93DictionaryErrorDomain
                                                   code:response.statusCode
                                               userInfo:@{NSLocalizedDescriptionKey:
                                                              [NSString stringWithFormat:@"Dictionary server returned HTTP %ld.", (long)response.statusCode]}];
            if (completion) completion(nil, httpErr);
            return;
        }
        K93DictionaryEntry *entry = [K93DictionaryService parseWiktionaryJSON:response.body
                                                                         word:normWord
                                                                     language:lang];
        if (!entry) {
            NSError *parseErr = [NSError errorWithDomain:K93DictionaryErrorDomain
                                                    code:-3
                                                userInfo:@{NSLocalizedDescriptionKey:
                                                               [NSString stringWithFormat:@"No definition found for \"%@\".", normWord]}];
            if (completion) completion(nil, parseErr);
            return;
        }
        [strongSelf storeEntryInCache:entry normalizedWord:normWord];
        if (completion) completion(entry, nil);
    }];
}

- (void)lookupWord:(NSString *)word
          language:(nullable NSString *)language
        completion:(K93DictionaryCompletionBlock)completion {
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdDictionary]) {
        NSError *disabledErr = [NSError errorWithDomain:K93DictionaryErrorDomain
                                                   code:-100
                                               userInfo:@{NSLocalizedDescriptionKey: @"Dictionary module is disabled in Modules & Extensions."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, disabledErr);
        });
        return;
    }

    NSString *normWord = [K93DictionaryService normalizeWord:word];
    if (normWord.length == 0) {
        NSError *emptyErr = [NSError errorWithDomain:K93DictionaryErrorDomain
                                                code:-1
                                            userInfo:@{NSLocalizedDescriptionKey: @"Enter a word to look up."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, emptyErr);
        });
        return;
    }

    NSString *resolvedLang = [K93DictionaryService resolveLanguage:language forWord:normWord];

    /* Tier 1: Instant offline StarDict lookup */
    K93DictionaryEntry *offlineEntry = [self offlineStarDictEntryForWord:word language:resolvedLang];
    if (offlineEntry) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(offlineEntry, nil);
        });
        return;
    }

    /* Tier 2: Instant offline lookup from SQLite dictionary_cache */
    K93DictionaryEntry *cached = [self cachedEntryForWord:normWord language:resolvedLang];
    if (cached) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(cached, nil);
        });
        return;
    }

    NSString *encoded = [normWord stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
    if (encoded.length == 0) {
        NSError *encErr = [NSError errorWithDomain:K93DictionaryErrorDomain
                                              code:-2
                                          userInfo:@{NSLocalizedDescriptionKey: @"Unable to encode word for lookup."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, encErr);
        });
        return;
    }

    /* 2. English uses dictionaryapi.dev primary with Wiktionary fallback; other languages use Wiktionary */
    if ([resolvedLang isEqualToString:@"en"]) {
        NSString *urlStr = [NSString stringWithFormat:@"https://api.dictionaryapi.dev/api/v2/entries/en/%@", encoded];
        NSDictionary *headers = @{@"Accept": @"application/json"};
        __weak typeof(self) weakSelf = self;
        [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                              urlString:urlStr
                                                headers:headers
                                                   body:nil
                                             completion:^(K93HTTPResponse *response) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!response.error && response.statusCode >= 200 && response.statusCode < 300) {
                K93DictionaryEntry *entry = [K93DictionaryService parseDictionaryAPIJSON:response.body
                                                                                    word:normWord
                                                                                language:resolvedLang];
                if (entry) {
                    [strongSelf storeEntryInCache:entry normalizedWord:normWord];
                    if (completion) completion(entry, nil);
                    return;
                }
            }
            /* Fallback to Wiktionary REST API */
            [strongSelf fetchWiktionaryWord:normWord
                                encodedWord:encoded
                                   language:resolvedLang
                                 completion:completion];
        }];
        return;
    }

    [self fetchWiktionaryWord:normWord
                  encodedWord:encoded
                     language:resolvedLang
                   completion:completion];
}

@end
