#import "K93StarDictManager.h"
#import "K93StarDictCore.h"
#import "../net/K93HTTPClient.h"
#include "miniz.h"
#include <stdlib.h>

NSString * const K93StarDictErrorDomain = @"org.olekkut.k93reader.stardict";
NSString * const K93StarDictDidChangeNotification = @"K93StarDictDidChangeNotification";

static NSString * const K93DefaultStarDictDir = @"/var/mobile/Documents/K93Reader/.dicts";

@implementation K93StarDictInfo

- (id)copyWithZone:(NSZone *)zone {
    K93StarDictInfo *c = [[K93StarDictInfo allocWithZone:zone] init];
    c.name = self.name;
    c.basename = self.basename;
    c.wordcount = self.wordcount;
    c.diskBytes = self.diskBytes;
    c.residentBytes = self.residentBytes;
    c.ready = self.ready;
    c.isDictZip = self.isDictZip;
    c.hasSyn = self.hasSyn;
    return c;
}

- (NSDictionary<NSString *, id> *)toJSONDictionary {
    return @{
        @"name": self.name ?: @"",
        @"basename": self.basename ?: @"",
        @"wordcount": @(self.wordcount),
        @"diskBytes": @(self.diskBytes),
        @"residentBytes": @(self.residentBytes),
        @"ready": @(self.ready)
    };
}

@end

@implementation K93StarDictLookupResult
@end

@interface K93StarDictSlot : NSObject
@property (nonatomic, strong) K93StarDictInfo *info;
@property (nonatomic, copy) NSString *ifoPath;
@property (nonatomic, assign) k93_stardict_t *handle;
@end

@implementation K93StarDictSlot
- (void)dealloc {
    if (_handle) {
        k93_stardict_close(_handle);
        _handle = NULL;
    }
}
@end

@interface K93StarDictManager ()
@property (nonatomic, copy, readwrite) NSString *dictionariesDirectory;
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong) dispatch_queue_t indexQueue;
@property (nonatomic, strong) NSMutableArray<K93StarDictSlot *> *slots;
@property (nonatomic, assign) BOOL hasScanned;
@end

@implementation K93StarDictManager

+ (instancetype)sharedManager {
    static K93StarDictManager *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93StarDictManager alloc] initWithDirectory:[self defaultDictionariesDirectory]];
    });
    return shared;
}

+ (NSString *)defaultDictionariesDirectory {
    return K93DefaultStarDictDir;
}

+ (BOOL)isAllowedDictionaryFilename:(NSString *)filename {
    if (filename.length == 0 || filename.length > 240) return NO;
    if ([filename hasPrefix:@"."]) return NO;
    if ([filename rangeOfString:@"/"].location != NSNotFound) return NO;
    if ([filename rangeOfString:@"\\"].location != NSNotFound) return NO;
    if ([filename rangeOfString:@".."].location != NSNotFound) return NO;

    NSString *lower = filename.lowercaseString;
    return ([lower hasSuffix:@".ifo"] ||
            [lower hasSuffix:@".idx"] ||
            [lower hasSuffix:@".idx.gz"] ||
            [lower hasSuffix:@".dict"] ||
            [lower hasSuffix:@".dict.dz"] ||
            [lower hasSuffix:@".syn"]);
}

+ (BOOL)isSafeBasename:(NSString *)basename {
    if (basename.length == 0 || basename.length > 220) return NO;
    if ([basename hasPrefix:@"."]) return NO;
    if ([basename rangeOfString:@"/"].location != NSNotFound) return NO;
    if ([basename rangeOfString:@"\\"].location != NSNotFound) return NO;
    if ([basename rangeOfString:@".."].location != NSNotFound) return NO;
    return YES;
}

- (instancetype)init {
    return [self initWithDirectory:[K93StarDictManager defaultDictionariesDirectory]];
}

- (instancetype)initWithDirectory:(NSString *)directoryPath {
    self = [super init];
    if (self) {
        _dictionariesDirectory = directoryPath.length > 0
            ? [directoryPath copy]
            : [[K93StarDictManager defaultDictionariesDirectory] copy];
        _lock = [[NSLock alloc] init];
        _indexQueue = dispatch_queue_create("org.olekkut.k93reader.stardict.index", DISPATCH_QUEUE_SERIAL);
        _slots = [NSMutableArray array];
        _hasScanned = NO;
    }
    return self;
}

- (void)dealloc {
    [self releaseResidentTables];
}

#pragma mark - Scanning & Indexing

- (uint64_t)diskBytesForBasename:(NSString *)basename inDirectory:(NSString *)dir {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *exts = @[@".ifo", @".idx", @".idx.gz", @".dict", @".dict.dz", @".syn", @".k93idx", @".k93syn"];
    uint64_t total = 0;
    for (NSString *ext in exts) {
        NSString *p = [dir stringByAppendingPathComponent:[basename stringByAppendingString:ext]];
        NSDictionary *attrs = [fm attributesOfItemAtPath:p error:nil];
        if (attrs) {
            total += [attrs fileSize];
        }
    }
    return total;
}

- (NSArray<K93StarDictSlot *> *)buildSlotsSnapshotFromDisk {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = self.dictionariesDirectory;
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) {
        return @[];
    }

    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:dir error:nil];
    if (items.count == 0) {
        return @[];
    }

    NSArray<NSString *> *sorted = [items sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    NSMutableArray<K93StarDictSlot *> *found = [NSMutableArray array];

    for (NSString *fname in sorted) {
        if (![fname.lowercaseString hasSuffix:@".ifo"] || fname.length <= 4) {
            continue;
        }
        NSString *basename = [fname substringToIndex:(fname.length - 4)];
        if (![K93StarDictManager isSafeBasename:basename]) {
            continue;
        }

        NSString *ifoPath = [dir stringByAppendingPathComponent:fname];
        k93_stardict_ifo_t ifo;
        k93_sd_error_t ifoRC = k93_stardict_parse_ifo(ifoPath.fileSystemRepresentation, &ifo);
        if (ifoRC != K93_SD_OK) {
            continue;
        }

        NSString *idxPath = [dir stringByAppendingPathComponent:[basename stringByAppendingString:@".idx"]];
        NSString *idxGzPath = [dir stringByAppendingPathComponent:[basename stringByAppendingString:@".idx.gz"]];
        NSString *dictPath = [dir stringByAppendingPathComponent:[basename stringByAppendingString:@".dict"]];
        NSString *dictDzPath = [dir stringByAppendingPathComponent:[basename stringByAppendingString:@".dict.dz"]];
        NSString *synPath = [dir stringByAppendingPathComponent:[basename stringByAppendingString:@".syn"]];

        BOOL hasIdx = ([fm fileExistsAtPath:idxPath] || [fm fileExistsAtPath:idxGzPath]);
        BOOL hasDictDz = [fm fileExistsAtPath:dictDzPath];
        BOOL hasDict = (hasDictDz || [fm fileExistsAtPath:dictPath]);
        BOOL hasSyn = [fm fileExistsAtPath:synPath];

        K93StarDictInfo *info = [[K93StarDictInfo alloc] init];
        info.name = [NSString stringWithUTF8String:ifo.bookname] ?: basename;
        info.basename = basename;
        info.wordcount = (NSUInteger)ifo.wordcount;
        info.isDictZip = hasDictDz;
        info.hasSyn = hasSyn;
        info.ready = NO;
        info.residentBytes = 0;

        if (hasIdx && hasDict) {
            /*
             * Prepare bundle on disk: one-time .idx.gz unpack + Stride-64 .k93idx/.k93syn build
             * and DictZip header validation, then close handle so stride tables stay lazy-loaded
             * (0 resident RAM until first lookup).
             */
            k93_stardict_t *probe = NULL;
            k93_sd_error_t openRC = k93_stardict_open(ifoPath.fileSystemRepresentation, &probe);
            if (openRC == K93_SD_OK && probe != NULL) {
                info.ready = YES;
                info.isDictZip = (k93_stardict_is_dictzip(probe) != 0);
                info.hasSyn = (k93_stardict_has_syn(probe) != 0);
                k93_stardict_close(probe);
            }
        }

        info.diskBytes = [self diskBytesForBasename:basename inDirectory:dir];

        K93StarDictSlot *slot = [[K93StarDictSlot alloc] init];
        slot.info = info;
        slot.ifoPath = ifoPath;
        slot.handle = NULL;
        [found addObject:slot];
    }

    return found;
}

- (NSArray<K93StarDictInfo *> *)snapshotInfosLocked {
    NSMutableArray<K93StarDictInfo *> *out = [NSMutableArray arrayWithCapacity:self.slots.count];
    for (K93StarDictSlot *slot in self.slots) {
        slot.info.residentBytes = slot.handle ? (NSUInteger)k93_stardict_resident_bytes(slot.handle) : 0;
        [out addObject:[slot.info copy]];
    }
    return out;
}

- (NSArray<K93StarDictInfo *> *)reloadDictionariesSync {
    NSArray<K93StarDictSlot *> *newSlots = [self buildSlotsSnapshotFromDisk];

    [self.lock lock];
    for (K93StarDictSlot *oldSlot in self.slots) {
        if (oldSlot.handle) {
            k93_stardict_close(oldSlot.handle);
            oldSlot.handle = NULL;
        }
    }
    [self.slots removeAllObjects];
    [self.slots addObjectsFromArray:newSlots];
    self.hasScanned = YES;
    NSArray<K93StarDictInfo *> *snapshot = [self snapshotInfosLocked];
    [self.lock unlock];

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93StarDictDidChangeNotification object:self];
    });
    return snapshot;
}

- (void)reloadDictionaries {
    [self reloadDictionariesWithCompletion:nil];
}

- (void)reloadDictionariesWithCompletion:(nullable void (^)(NSArray<K93StarDictInfo *> *dicts))completion {
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.indexQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSArray<K93StarDictInfo *> *snapshot = [strongSelf reloadDictionariesSync];
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(snapshot);
            });
        }
    });
}

#pragma mark - Queries & Metadata

- (NSArray<K93StarDictInfo *> *)dictionaries {
    [self.lock lock];
    BOOL scanned = self.hasScanned;
    [self.lock unlock];
    if (!scanned) {
        return [self reloadDictionariesSync];
    }

    [self.lock lock];
    NSArray<K93StarDictInfo *> *snapshot = [self snapshotInfosLocked];
    [self.lock unlock];
    return snapshot;
}

- (NSArray<NSDictionary<NSString *, id> *> *)dictionariesJSONArray {
    NSArray<K93StarDictInfo *> *list = [self dictionaries];
    NSMutableArray<NSDictionary<NSString *, id> *> *arr = [NSMutableArray arrayWithCapacity:list.count];
    for (K93StarDictInfo *info in list) {
        [arr addObject:[info toJSONDictionary]];
    }
    return arr;
}

- (NSUInteger)dictionaryCount {
    return [self dictionaries].count;
}

- (NSUInteger)readyDictionaryCount {
    NSUInteger count = 0;
    for (K93StarDictInfo *info in [self dictionaries]) {
        if (info.ready) count++;
    }
    return count;
}

- (NSUInteger)totalResidentBytes {
    [self.lock lock];
    NSUInteger total = 0;
    for (K93StarDictSlot *slot in self.slots) {
        if (slot.handle) {
            total += (NSUInteger)k93_stardict_resident_bytes(slot.handle);
        }
    }
    [self.lock unlock];
    return total;
}

#pragma mark - Lookup

static BOOL k93_stardict_basenameMatchesLanguage(NSString *basename, NSString *lang) {
    if (lang.length == 0 || [lang isEqualToString:@"auto"]) return YES;
    NSString *lower = basename.lowercaseString ?: @"";
    NSString *l = lang.lowercaseString;
    if (lower.length == 0) return YES;

    /* Detect explicit 2-letter language pair tags like "en-pl", "wikdict-en-ru", "ru_en" */
    NSArray<NSString *> *knownLangs = @[@"en", @"pl", @"ru", @"de", @"fr", @"es", @"it", @"pt", @"uk", @"cs", @"ja", @"zh"];
    NSCharacterSet *sepSet = [NSCharacterSet characterSetWithCharactersInString:@"-_ ."];
    NSArray<NSString *> *tokens = [lower componentsSeparatedByCharactersInSet:sepSet];
    BOOL hasAnyLangToken = NO;
    BOOL matchedRequested = NO;
    for (NSString *tok in tokens) {
        if (tok.length == 2 && [knownLangs containsObject:tok]) {
            hasAnyLangToken = YES;
            if ([tok isEqualToString:l]) {
                matchedRequested = YES;
            }
        }
    }
    /* Untagged custom dictionaries match any language; explicitly tagged pairs must include requested lang */
    return (!hasAnyLangToken || matchedRequested);
}

- (nullable K93StarDictLookupResult *)lookupWord:(NSString *)word {
    return [self lookupWord:word preferredLanguage:nil];
}

- (nullable K93StarDictLookupResult *)lookupWord:(NSString *)word
                               preferredLanguage:(nullable NSString *)preferredLanguage {
    NSString *trimmed = [word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return nil;

    [self.lock lock];
    BOOL scanned = self.hasScanned;
    [self.lock unlock];
    if (!scanned) {
        [self reloadDictionariesSync];
    }

    const char *cWord = trimmed.UTF8String;
    if (!cWord || !cWord[0]) return nil;

    NSString *normLang = [preferredLanguage stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if (normLang.length == 0 || [normLang isEqualToString:@"auto"]) {
        normLang = nil;
    }

    K93StarDictLookupResult *found = nil;

    [self.lock lock];
    for (K93StarDictSlot *slot in self.slots) {
        if (!slot.info.ready) continue;
        if (normLang != nil && !k93_stardict_basenameMatchesLanguage(slot.info.basename ?: @"", normLang)) {
            continue;
        }

        /* Lazily load Stride-64 table on first lookup */
        if (!slot.handle) {
            k93_stardict_t *h = NULL;
            if (k93_stardict_open(slot.ifoPath.fileSystemRepresentation, &h) == K93_SD_OK && h != NULL) {
                slot.handle = h;
                slot.info.residentBytes = (NSUInteger)k93_stardict_resident_bytes(h);
            } else {
                continue;
            }
        }

        k93_stardict_result_t res;
        k93_sd_error_t rc = k93_stardict_lookup(slot.handle, cWord, &res);
        if (rc == K93_SD_OK && res.definition && res.definition_len > 0) {
            NSString *defStr = [[NSString alloc] initWithBytes:res.definition
                                                        length:res.definition_len
                                                      encoding:NSUTF8StringEncoding];
            if (defStr.length == 0) {
                defStr = [NSString stringWithUTF8String:res.definition];
            }
            if (defStr.length > 0) {
                K93StarDictLookupResult *item = [[K93StarDictLookupResult alloc] init];
                item.word = [NSString stringWithUTF8String:res.matched_word] ?: trimmed;
                item.queryWord = trimmed;
                item.bookname = slot.info.name ?: slot.info.basename;
                item.basename = slot.info.basename ?: @"";
                item.phonetic = res.phonetic[0] ? ([NSString stringWithUTF8String:res.phonetic] ?: @"") : @"";
                item.definition = defStr;
                item.matchKind = (NSInteger)res.match_kind;
                found = item;
            }
            k93_stardict_result_free(&res);
            if (found) break;
        } else {
            k93_stardict_result_free(&res);
        }
    }
    [self.lock unlock];

    return found;
}

#pragma mark - Delete & Memory Release

- (BOOL)deleteDictionaryWithBasename:(NSString *)basename
                               error:(NSError * _Nullable * _Nullable)error {
    if (![K93StarDictManager isSafeBasename:basename]) {
        if (error) {
            *error = [NSError errorWithDomain:K93StarDictErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Invalid dictionary basename."}];
        }
        return NO;
    }

    [self.lock lock];
    NSMutableIndexSet *toRemove = [NSMutableIndexSet indexSet];
    [self.slots enumerateObjectsUsingBlock:^(K93StarDictSlot *slot, NSUInteger idx, BOOL *stop) {
        (void)stop;
        if ([slot.info.basename isEqualToString:basename]) {
            if (slot.handle) {
                k93_stardict_close(slot.handle);
                slot.handle = NULL;
            }
            [toRemove addIndex:idx];
        }
    }];
    if (toRemove.count > 0) {
        [self.slots removeObjectsAtIndexes:toRemove];
    }
    [self.lock unlock];

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *exts = @[@".ifo", @".idx", @".idx.gz", @".dict", @".dict.dz", @".syn", @".k93idx", @".k93syn"];
    BOOL removedAny = NO;
    NSError *lastErr = nil;
    for (NSString *ext in exts) {
        NSString *p = [self.dictionariesDirectory stringByAppendingPathComponent:[basename stringByAppendingString:ext]];
        if ([fm fileExistsAtPath:p]) {
            NSError *rmErr = nil;
            if ([fm removeItemAtPath:p error:&rmErr]) {
                removedAny = YES;
            } else if (rmErr) {
                lastErr = rmErr;
            }
        }
    }

    if (!removedAny) {
        if (error) {
            *error = lastErr ?: [NSError errorWithDomain:K93StarDictErrorDomain
                                                    code:404
                                                userInfo:@{NSLocalizedDescriptionKey: @"Dictionary bundle not found."}];
        }
        return NO;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93StarDictDidChangeNotification object:self];
    });
    return YES;
}

- (void)releaseResidentTables {
    [self.lock lock];
    for (K93StarDictSlot *slot in self.slots) {
        if (slot.handle) {
            k93_stardict_close(slot.handle);
            slot.handle = NULL;
        }
        slot.info.residentBytes = 0;
    }
    [self.lock unlock];
}

#pragma mark - Curated Open-Source WikDict StarDict Downloader

+ (NSArray<NSDictionary<NSString *, id> *> *)wikDictCatalog {
    static NSArray<NSDictionary<NSString *, id> *> *catalog = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSArray<NSString *> *> *pairs = @[
            @[@"en-pl", @"English to Polish"],
            @[@"pl-en", @"Polish to English"],
            @[@"en-ru", @"English to Russian"],
            @[@"ru-en", @"Russian to English"],
            @[@"en-de", @"English to German"],
            @[@"de-en", @"German to English"],
            @[@"en-fr", @"English to French"],
            @[@"en-es", @"English to Spanish"]
        ];
        NSMutableArray<NSDictionary<NSString *, id> *> *list = [NSMutableArray arrayWithCapacity:pairs.count];
        for (NSArray<NSString *> *item in pairs) {
            NSString *p = item[0];
            NSString *title = item[1];
            NSString *url = [NSString stringWithFormat:@"https://download.wikdict.com/dictionaries/stardict/wikdict-%@.zip", p];
            [list addObject:@{
                @"pair": p,
                @"title": title,
                @"url": url
            }];
        }
        catalog = [list copy];
    });
    return catalog;
}

+ (nullable NSString *)wikDictURLStringForPair:(NSString *)pair {
    NSString *clean = [pair stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if (clean.length == 0) return nil;
    for (NSDictionary<NSString *, id> *entry in [self wikDictCatalog]) {
        if ([entry[@"pair"] isEqualToString:clean]) {
            return entry[@"url"];
        }
    }
    return nil;
}

- (BOOL)isWikDictPairInstalled:(NSString *)pair inList:(NSArray<K93StarDictInfo *> *)installed {
    NSString *clean = pair.lowercaseString;
    NSString *prefixed = [@"wikdict-" stringByAppendingString:clean];
    for (K93StarDictInfo *info in installed) {
        if (!info.ready) continue;
        NSString *bn = info.basename.lowercaseString ?: @"";
        if ([bn isEqualToString:clean] ||
            [bn isEqualToString:prefixed] ||
            [bn hasSuffix:[@"-" stringByAppendingString:clean]] ||
            [bn hasPrefix:[clean stringByAppendingString:@"-"]]) {
            return YES;
        }
    }
    return NO;
}

- (NSArray<NSDictionary<NSString *, id> *> *)wikDictCatalogWithStatus {
    NSArray<K93StarDictInfo *> *installed = [self dictionaries];
    NSArray<NSDictionary<NSString *, id> *> *base = [K93StarDictManager wikDictCatalog];
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray arrayWithCapacity:base.count];
    for (NSDictionary<NSString *, id> *entry in base) {
        NSString *pair = entry[@"pair"];
        BOOL isInst = [self isWikDictPairInstalled:pair inList:installed];
        [out addObject:@{
            @"pair": pair,
            @"title": entry[@"title"] ?: pair,
            @"url": entry[@"url"] ?: @"",
            @"installed": @(isInst)
        }];
    }
    return out;
}

- (void)downloadWikDictPair:(NSString *)pair
                 completion:(void (^)(BOOL success, NSString * _Nullable installedBasename, NSError * _Nullable error))completion {
    [self downloadWikDictPair:pair progress:nil completion:completion];
}

- (void)downloadWikDictPair:(NSString *)pair
                   progress:(nullable void (^)(int64_t bytesReceived, int64_t expectedBytes))progress
                 completion:(void (^)(BOOL success, NSString * _Nullable installedBasename, NSError * _Nullable error))completion {
    NSString *cleanPair = [pair stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    NSString *urlString = [K93StarDictManager wikDictURLStringForPair:cleanPair];
    if (urlString.length == 0) {
        NSError *err = [NSError errorWithDomain:K93StarDictErrorDomain
                                           code:400
                                       userInfo:@{NSLocalizedDescriptionKey: @"Unsupported WikDict language pair."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, nil, err);
        });
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:self.dictionariesDirectory
       withIntermediateDirectories:YES
                        attributes:nil
                             error:&dirErr]) {
        NSError *outErr = dirErr ?: [NSError errorWithDomain:K93StarDictErrorDomain
                                                        code:500
                                                    userInfo:@{NSLocalizedDescriptionKey: @"Unable to create dictionaries directory."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, nil, outErr);
        });
        return;
    }

    NSString *tmpName = [NSString stringWithFormat:@"k93-wikdict-%@-%u.zip", cleanPair, (unsigned int)arc4random()];
    NSString *tmpZipPath = [NSTemporaryDirectory() stringByAppendingPathComponent:tmpName];
    [fm removeItemAtPath:tmpZipPath error:nil];

    NSDictionary<NSString *, NSString *> *headers = @{
        @"User-Agent": @"K93Reader/0.8.0 (iOS; StarDict)",
        @"Accept": @"application/zip, application/octet-stream, */*"
    };

    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] downloadURLString:urlString
                                         toFilePath:tmpZipPath
                                            headers:headers
                                           progress:progress
                                         completion:^(BOOL success, NSInteger statusCode, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            [[NSFileManager defaultManager] removeItemAtPath:tmpZipPath error:nil];
            return;
        }
        if (!success || error != nil || statusCode < 200 || statusCode >= 300) {
            [[NSFileManager defaultManager] removeItemAtPath:tmpZipPath error:nil];
            NSError *dlErr = error ?: [NSError errorWithDomain:K93StarDictErrorDomain
                                                          code:(statusCode > 0 ? statusCode : -10)
                                                      userInfo:@{NSLocalizedDescriptionKey:
                                                                     [NSString stringWithFormat:@"Download failed (HTTP %ld).", (long)statusCode]}];
            if (completion) completion(NO, nil, dlErr);
            return;
        }

        /* Extract allowed StarDict bundle files via miniz & build Stride-64 sidecars on background serial queue */
        dispatch_async(strongSelf.indexQueue, ^{
            NSFileManager *bgFM = [NSFileManager defaultManager];
            NSString *dictDir = strongSelf.dictionariesDirectory;
            NSError *extractErr = nil;
            NSString *installedBase = nil;
            NSUInteger extractedFiles = 0;

            mz_zip_archive zip;
            memset(&zip, 0, sizeof(zip));
            if (!mz_zip_reader_init_file(&zip, tmpZipPath.fileSystemRepresentation, 0)) {
                [bgFM removeItemAtPath:tmpZipPath error:nil];
                extractErr = [NSError errorWithDomain:K93StarDictErrorDomain
                                                 code:-20
                                             userInfo:@{NSLocalizedDescriptionKey: @"Downloaded WikDict archive is invalid or corrupt."}];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(NO, nil, extractErr);
                });
                return;
            }

            const uint64_t kMaxEntryBytes = 150ULL * 1024ULL * 1024ULL;
            mz_uint numFiles = mz_zip_reader_get_num_files(&zip);
            for (mz_uint i = 0; i < numFiles; i++) {
                if (mz_zip_reader_is_file_a_directory(&zip, i)) {
                    continue;
                }
                mz_zip_archive_file_stat st;
                memset(&st, 0, sizeof(st));
                if (!mz_zip_reader_file_stat(&zip, i, &st)) {
                    continue;
                }
                if (st.m_uncomp_size == 0 || st.m_uncomp_size > kMaxEntryBytes) {
                    continue;
                }
                NSString *rawPath = [NSString stringWithUTF8String:st.m_filename];
                if (rawPath.length == 0) continue;
                /* Normalize Windows/POSIX separators and take only the safe leaf filename */
                NSString *normPath = [rawPath stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
                if ([normPath rangeOfString:@".."].location != NSNotFound) continue;
                NSString *leaf = normPath.lastPathComponent;
                if (![K93StarDictManager isAllowedDictionaryFilename:leaf]) {
                    continue;
                }

                NSString *destPath = [dictDir stringByAppendingPathComponent:leaf];
                [bgFM removeItemAtPath:destPath error:nil];
                if (mz_zip_reader_extract_to_file(&zip, i, destPath.fileSystemRepresentation, 0)) {
                    extractedFiles++;
                    if ([leaf.lowercaseString hasSuffix:@".ifo"] && leaf.length > 4) {
                        installedBase = [leaf substringToIndex:(leaf.length - 4)];
                    }
                }
            }

            mz_zip_reader_end(&zip);
            [bgFM removeItemAtPath:tmpZipPath error:nil];

            if (installedBase.length == 0 || extractedFiles < 2) {
                extractErr = [NSError errorWithDomain:K93StarDictErrorDomain
                                                 code:-21
                                             userInfo:@{NSLocalizedDescriptionKey: @"Archive did not contain a complete StarDict bundle (.ifo/.idx/.dict)."}];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(NO, nil, extractErr);
                });
                return;
            }

            /* Remove any stale Stride-64 sidecars before rebuilding fresh index */
            [bgFM removeItemAtPath:[dictDir stringByAppendingPathComponent:[installedBase stringByAppendingString:@".k93idx"]] error:nil];
            [bgFM removeItemAtPath:[dictDir stringByAppendingPathComponent:[installedBase stringByAppendingString:@".k93syn"]] error:nil];

            NSArray<K93StarDictInfo *> *reloaded = [strongSelf reloadDictionariesSync];
            BOOL isReady = NO;
            for (K93StarDictInfo *info in reloaded) {
                if ([info.basename isEqualToString:installedBase] && info.ready) {
                    isReady = YES;
                    break;
                }
            }

            if (!isReady) {
                extractErr = [NSError errorWithDomain:K93StarDictErrorDomain
                                                 code:-22
                                             userInfo:@{NSLocalizedDescriptionKey: @"Extracted dictionary failed Stride-64 indexing."}];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(isReady, isReady ? installedBase : nil, extractErr);
            });
        });
    }];
}

@end
