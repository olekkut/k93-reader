#import "K93LibraryManager.h"
#import "K93EPUBParser.h"
#import "K93PDFDocument.h"
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
#import "K93DjVuDocument.h"
#endif
#import "K93FB2Parser.h"
#import "K93MOBIParser.h"
#import "K93RTFParser.h"
#import "K93HTMLParser.h"
#import "K93DOCXParser.h"
#import "K93CBZDocument.h"
#import "K93MarkupParser.h"
#import "K93AudiobookDocument.h"
#import "K93ModuleRegistry.h"
#import "K93MemoryCoordinator.h"
#import "K93PartialMD5.h"
#import "K93BookCoverGenerator.h"

#import <ImageIO/ImageIO.h>
#import <math.h>

static const CGFloat kK93DiskCoverMaxWidth    = 336.0;
static const CGFloat kK93DiskCoverMaxHeight   = 504.0;
static const CGFloat kK93MemoryCoverMinMaxDim = 360.0;
static const CGFloat kK93MemoryCoverMaxDim    = 504.0;

extern NSDictionary<NSString *, id> *K93CBZExtractComicInfoMetadata(NSString *filePath);

NSString *const K93LibraryDidChangeNotification = @"K93LibraryDidChangeNotification";
NSString *const K93DefaultLibraryDirectory      = @"/var/mobile/Documents/K93Reader";

@interface K93LibraryManager ()
@property (nonatomic, readwrite, copy) NSString *rootDirectory;
@property (nonatomic, readwrite, copy) NSString *coversDirectory;
@property (nonatomic, readwrite, strong) K93Database *database;
@property (nonatomic, strong) NSCache *coverCache;
@property (nonatomic, strong) NSMutableSet<NSString *> *coverMissPaths;
@property (nonatomic, strong) dispatch_queue_t scanQueue;
@property (nonatomic, strong) dispatch_queue_t coverQueue;
@end

@implementation K93LibraryManager

+ (instancetype)sharedManager {
    static K93LibraryManager *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93LibraryManager alloc] initWithRootDirectory:K93DefaultLibraryDirectory
                                                         database:[K93Database sharedDatabase]];
    });
    return shared;
}

- (instancetype)initWithRootDirectory:(NSString *)rootDir database:(K93Database *)database {
    self = [super init];
    if (!self) return nil;

    _rootDirectory = [rootDir copy];
    _coversDirectory = [rootDir stringByAppendingPathComponent:@".covers"];
    if (database != nil) {
        _database = database;
    } else {
        NSString *dbPath = [rootDir stringByAppendingPathComponent:@"library.sqlite"];
        _database = [[K93Database alloc] initWithPath:dbPath error:nil];
    }

    _coverCache = [[NSCache alloc] init];
    _coverCache.countLimit = 24;
    _coverCache.totalCostLimit = 4 * 1024 * 1024; /* Strict 4 MB RAM cap for iPad 2 */
    _coverMissPaths = [NSMutableSet set];

    _scanQueue = dispatch_queue_create("org.olekkut.k93reader.library", DISPATCH_QUEUE_SERIAL);
    _coverQueue = dispatch_queue_create("org.olekkut.k93reader.covers", DISPATCH_QUEUE_SERIAL);
    dispatch_set_target_queue(_coverQueue, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));

    [self ensureDirectoriesExist];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryWarning:)
                                                 name:UIApplicationDidReceiveMemoryWarningNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryCoordinatorTier:)
                                                 name:K93MemoryCoordinatorDidTriggerTierNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleModuleRegistryChange:)
                                                 name:K93ModuleRegistryDidChangeNotification
                                               object:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)handleMemoryWarning:(NSNotification *)note {
    (void)note;
    [self clearMemoryCache];
}

- (void)handleMemoryCoordinatorTier:(NSNotification *)note {
    NSNumber *tierNum = note.userInfo[K93MemoryCoordinatorTierKey];
    if (tierNum.integerValue >= K93MemoryTier1) {
        [self clearMemoryCache];
    }
}

- (void)handleModuleRegistryChange:(NSNotification *)note {
    NSString *modId = note.userInfo[K93ModuleRegistryChangedModuleIdKey];
    if (modId.length > 0) {
        K93ModuleDescriptor *desc = [[K93ModuleRegistry sharedRegistry] moduleWithId:modId];
        if (desc != nil && desc.category == K93ModuleCategoryFormat && desc.enabled) {
            [self scanLibraryAsyncWithCompletion:nil];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                            object:self];
    });
}

- (void)clearMemoryCache {
    [self.coverCache removeAllObjects];
    @synchronized(self.coverMissPaths) {
        [self.coverMissPaths removeAllObjects];
    }
    [[K93BookCoverGenerator sharedGenerator] clearCache];
}

- (void)clearAllCaches {
    [self clearMemoryCache];
    [self.database clearChapterCache];

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:self.coversDirectory error:nil];
    for (NSString *f in files) {
        if ([f.lowercaseString hasSuffix:@".jpg"] || [f.lowercaseString hasSuffix:@".jpeg"] || [f.lowercaseString hasSuffix:@".png"]) {
            NSString *full = [self.coversDirectory stringByAppendingPathComponent:f];
            [fm removeItemAtPath:full error:nil];
        }
    }

    NSArray<K93Book *> *allBooks = [self.database allBooksSortedBy:K93SortOrderRecent searchQuery:nil];
    for (K93Book *b in allBooks) {
        if (b.coverCachePath.length > 0 && b.bookId > 0) {
            [self.database updateCoverCachePath:@"" forBookId:b.bookId];
        }
    }
}

- (void)clearThumbnailAndPaginationCaches {
    [self clearAllCaches];
}

- (K93CacheStats *)cacheStats {
    K93CacheStats *stats = [[K93CacheStats alloc] init];
    NSArray<K93Book *> *books = [self.database allBooksSortedBy:K93SortOrderRecent searchQuery:nil];
    stats.bookCount = (NSInteger)books.count;
    int64_t libBytes = 0;
    for (K93Book *b in books) {
        if (b.fileSize > 0) libBytes += b.fileSize;
    }
    stats.libraryTotalBytes = libBytes;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *coverFiles = [fm contentsOfDirectoryAtPath:self.coversDirectory error:nil];
    NSInteger coverCount = 0;
    int64_t coverBytes = 0;
    for (NSString *f in coverFiles) {
        if ([f hasPrefix:@"."]) continue;
        NSString *full = [self.coversDirectory stringByAppendingPathComponent:f];
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
        if (attrs != nil) {
            coverCount++;
            coverBytes += [attrs[NSFileSize] longLongValue];
        }
    }
    stats.coverDiskFileCount = coverCount;
    stats.coverDiskBytes = coverBytes;
    stats.chapterCacheEntryCount = [self.database chapterCacheCount];
    return stats;
}

- (BOOL)ensureDirectoriesExist {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL ok1 = [fm createDirectoryAtPath:self.rootDirectory
             withIntermediateDirectories:YES
                              attributes:nil
                                   error:nil];
    BOOL ok2 = [fm createDirectoryAtPath:self.coversDirectory
             withIntermediateDirectories:YES
                              attributes:nil
                                   error:nil];
    return ok1 && ok2;
}

#pragma mark - Thumbnail Helpers

static UIImage *K93DecodeCoverImageData(NSData *data, CGFloat maxPixelDim) {
    if (data.length == 0) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (src == NULL) return nil;

    CGFloat desiredMax = maxPixelDim;
    if (desiredMax < 64.0) desiredMax = kK93MemoryCoverMinMaxDim;

    /* Inspect native pixel dimensions without decoding so we NEVER upscale tiny thumbnails. */
    CGFloat srcMax = 0.0;
    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
    if (props != NULL) {
        NSNumber *pw = (__bridge NSNumber *)CFDictionaryGetValue(props, kCGImagePropertyPixelWidth);
        NSNumber *ph = (__bridge NSNumber *)CFDictionaryGetValue(props, kCGImagePropertyPixelHeight);
        if (pw != nil && ph != nil) {
            srcMax = (CGFloat)fmax(pw.doubleValue, ph.doubleValue);
        }
        CFRelease(props);
    }

    CGFloat finalMax = (srcMax > 0.0 && srcMax < desiredMax) ? srcMax : desiredMax;
    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @((NSInteger)ceil(finalMax))
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (cgImg == NULL) return nil;

    UIImage *img = [UIImage imageWithCGImage:cgImg scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(cgImg);
    return img;
}

static UIImage *K93DownsampleImageData(NSData *data, CGSize maxSize) {
    CGFloat maxDim = (CGFloat)fmax(maxSize.width, maxSize.height);
    if (maxDim < kK93MemoryCoverMinMaxDim) {
        maxDim = kK93MemoryCoverMinMaxDim;
    }
    if (maxDim > kK93MemoryCoverMaxDim) {
        maxDim = kK93MemoryCoverMaxDim;
    }
    return K93DecodeCoverImageData(data, maxDim);
}

- (NSString *)writeCoverThumbnailImage:(UIImage *)image forMD5:(NSString *)md5 {
    if (image == nil || md5.length == 0) return @"";
    [self ensureDirectoriesExist];
    NSString *coverPath = [self.coversDirectory stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"%@.jpg", md5]];
    NSData *jpeg = UIImageJPEGRepresentation(image, 0.86);
    if (jpeg.length > 0 && [jpeg writeToFile:coverPath atomically:YES]) {
        return coverPath;
    }
    return @"";
}

#pragma mark - Indexing

- (NSString *)folderRelPathForFilePath:(NSString *)filePath {
    if (filePath.length == 0 || self.rootDirectory.length == 0) return @"";
    NSString *stdRoot = self.rootDirectory.stringByStandardizingPath;
    NSString *stdDir = [filePath stringByDeletingLastPathComponent].stringByStandardizingPath;
    if ([stdDir isEqualToString:stdRoot]) return @"";
    NSString *prefix = [stdRoot hasSuffix:@"/"] ? stdRoot : [stdRoot stringByAppendingString:@"/"];
    if ([stdDir hasPrefix:prefix]) {
        NSString *rel = [stdDir substringFromIndex:prefix.length];
        while ([rel hasPrefix:@"/"]) rel = [rel substringFromIndex:1];
        while ([rel hasSuffix:@"/"]) rel = [rel substringToIndex:rel.length - 1];
        return rel;
    }
    return @"";
}

- (K93Book *)indexFileAtPath:(NSString *)filePath existing:(K93Book *)existing {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:filePath error:nil];
    if (attrs == nil) return nil;

    K93BookFormat fmt = K93BookFormatFromPath(filePath);
    if (fmt == K93BookFormatUnknown) return nil;
    if (![[K93ModuleRegistry sharedRegistry] isBookFormatEnabled:fmt]) return nil;

    int64_t fsize = [attrs[NSFileSize] longLongValue];
    double fmtime = [attrs[NSFileModificationDate] timeIntervalSince1970];
    NSString *relFolder = [self folderRelPathForFilePath:filePath];

    BOOL needsAudioMetadata = (K93BookFormatIsAudiobook(fmt) && existing.durationSeconds <= 0.0);
    BOOL folderChanged = (existing != nil && ![(existing.folderRelPath ?: @"") isEqualToString:relFolder]);
    if (existing != nil &&
        !needsAudioMetadata &&
        !folderChanged &&
        existing.fileSize == fsize &&
        fabs(existing.fileMtime - fmtime) < 1.0 &&
        existing.partialMD5.length == 32) {
        return existing;
    }

    K93Book *book = existing ? [existing copy] : [[K93Book alloc] init];
    book.filePath = filePath;
    book.fileName = filePath.lastPathComponent;
    book.format = fmt;
    book.fileSize = fsize;
    book.fileMtime = fmtime;
    book.folderRelPath = relFolder;
    if (book.addedAt <= 0) {
        book.addedAt = [[NSDate date] timeIntervalSince1970];
    }

    char md5Hex[K93_MD5_HEX_LEN + 1] = {0};
    if (k93_partial_md5_file(filePath.UTF8String, md5Hex) == 0) {
        book.partialMD5 = [NSString stringWithUTF8String:md5Hex];
    } else {
        book.partialMD5 = @"";
    }

    NSString *baseName = filePath.lastPathComponent;
    NSString *strippedName = [baseName.lowercaseString hasSuffix:@".fb2.zip"]
        ? [baseName substringToIndex:(baseName.length - 8)]
        : [baseName stringByDeletingPathExtension];
    NSString *defaultTitle = [strippedName stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    book.title = defaultTitle;
    book.author = @"";
    book.language = @"";

    UIImage *coverImg = nil;
    CGSize thumbSize = CGSizeMake(kK93DiskCoverMaxWidth, kK93DiskCoverMaxHeight);

    @autoreleasepool {
        if (fmt == K93BookFormatEPUB) {
            NSData *coverData = nil;
            NSDictionary *meta = [K93EPUBParser extractMetadataAtPath:filePath coverData:&coverData];
            if ([meta[@"title"] length] > 0) book.title = meta[@"title"];
            if ([meta[@"author"] length] > 0) book.author = meta[@"author"];
            if ([meta[@"language"] length] > 0) book.language = meta[@"language"];
            if ([meta[@"seriesName"] length] > 0) book.seriesName = meta[@"seriesName"];
            if ([meta[@"seriesIndex"] doubleValue] > 0.0) book.seriesIndex = [meta[@"seriesIndex"] doubleValue];
            if (coverData.length > 0) {
                coverImg = K93DownsampleImageData(coverData, thumbSize);
            }
        } else if (fmt == K93BookFormatPDF) {
            K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:filePath];
            if (pdf != nil) {
                if (pdf.title.length > 0) book.title = pdf.title;
                if (pdf.author.length > 0) book.author = pdf.author;
                book.totalPages = pdf.pageCount;
                coverImg = [pdf thumbnailForCoverSize:thumbSize];
            }
        } else if (fmt == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
            K93DjVuDocument *djvu = [[K93DjVuDocument alloc] initWithFilePath:filePath];
            if (djvu != nil) {
                if (djvu.title.length > 0) book.title = djvu.title;
                if (djvu.author.length > 0) book.author = djvu.author;
                book.totalPages = djvu.pageCount;
                coverImg = [djvu thumbnailForCoverSize:thumbSize];
            }
#endif
        } else if (fmt == K93BookFormatFB2) {
            NSData *coverData = nil;
            NSDictionary *meta = [K93FB2Parser extractMetadataAtPath:filePath coverData:&coverData];
            if ([meta[@"title"] length] > 0) book.title = meta[@"title"];
            if ([meta[@"author"] length] > 0) book.author = meta[@"author"];
            if ([meta[@"language"] length] > 0) book.language = meta[@"language"];
            if ([meta[@"seriesName"] length] > 0) book.seriesName = meta[@"seriesName"];
            if ([meta[@"seriesIndex"] doubleValue] > 0.0) book.seriesIndex = [meta[@"seriesIndex"] doubleValue];
            if (coverData.length > 0) {
                coverImg = K93DownsampleImageData(coverData, thumbSize);
            }
        } else if (fmt == K93BookFormatMOBI) {
            NSData *coverData = nil;
            NSDictionary *meta = [K93MOBIParser extractMetadataAtPath:filePath coverData:&coverData];
            if ([meta[@"title"] length] > 0) book.title = meta[@"title"];
            if ([meta[@"author"] length] > 0) book.author = meta[@"author"];
            if ([meta[@"language"] length] > 0) book.language = meta[@"language"];
            if (coverData.length > 0) {
                coverImg = K93DownsampleImageData(coverData, thumbSize);
            }
        } else if (fmt == K93BookFormatRTF) {
            NSData *coverData = nil;
            NSDictionary *meta = [K93RTFParser extractMetadataAtPath:filePath coverData:&coverData];
            if ([meta[@"title"] length] > 0) book.title = meta[@"title"];
            if ([meta[@"author"] length] > 0) book.author = meta[@"author"];
            if ([meta[@"language"] length] > 0) book.language = meta[@"language"];
            if (coverData.length > 0) {
                coverImg = K93DownsampleImageData(coverData, thumbSize);
            }
        } else if (fmt == K93BookFormatHTML) {
            NSData *coverData = nil;
            NSDictionary *meta = [K93HTMLParser extractMetadataAtPath:filePath coverData:&coverData];
            if ([meta[@"title"] length] > 0) book.title = meta[@"title"];
            if ([meta[@"author"] length] > 0) book.author = meta[@"author"];
            if ([meta[@"language"] length] > 0) book.language = meta[@"language"];
            if (coverData.length > 0) {
                coverImg = K93DownsampleImageData(coverData, thumbSize);
            }
        } else if (fmt == K93BookFormatDOCX) {
            NSData *coverData = nil;
            NSDictionary *meta = [K93DOCXParser extractMetadataAtPath:filePath coverData:&coverData];
            if ([meta[@"title"] length] > 0) book.title = meta[@"title"];
            if ([meta[@"author"] length] > 0) book.author = meta[@"author"];
            if ([meta[@"language"] length] > 0) book.language = meta[@"language"];
            if (coverData.length > 0) {
                coverImg = K93DownsampleImageData(coverData, thumbSize);
            }
        } else if (fmt == K93BookFormatCBZ) {
            NSDictionary *comicMeta = K93CBZExtractComicInfoMetadata(filePath);
            if ([comicMeta[@"title"] length] > 0) book.title = comicMeta[@"title"];
            if ([comicMeta[@"author"] length] > 0) book.author = comicMeta[@"author"];
            if ([comicMeta[@"seriesName"] length] > 0) book.seriesName = comicMeta[@"seriesName"];
            if ([comicMeta[@"seriesIndex"] doubleValue] > 0.0) book.seriesIndex = [comicMeta[@"seriesIndex"] doubleValue];
            K93CBZDocument *cbz = [[K93CBZDocument alloc] initWithFilePath:filePath];
            if (cbz != nil) {
                book.totalPages = cbz.pageCount;
                coverImg = [cbz thumbnailForCoverSize:thumbSize];
            }
        } else if (fmt == K93BookFormatMD) {
            NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:filePath];
            NSData *headData = [fh readDataOfLength:4096];
            [fh closeFile];
            if (headData.length > 0) {
                NSString *head = [K93MarkupParser decodeTextDataWithUTF8OrWin1250:headData];
                NSArray<NSString *> *lines = [head componentsSeparatedByCharactersInSet:
                                              [NSCharacterSet newlineCharacterSet]];
                for (NSString *line in lines) {
                    NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                    if ([t hasPrefix:@"# "]) {
                        NSString *h1 = [[t substringFromIndex:2] stringByTrimmingCharactersInSet:
                                        [NSCharacterSet whitespaceCharacterSet]];
                        if (h1.length > 0) {
                            book.title = h1;
                        }
                        break;
                    }
                }
            }
        } else if (K93BookFormatIsAudiobook(fmt)) {
            NSData *artworkData = nil;
            NSDictionary<NSString *, id> *meta = [K93AudiobookDocument extractMetadataAtPath:filePath
                                                                                 artworkData:&artworkData];
            if (meta != nil) {
                if ([meta[@"title"] length] > 0) book.title = meta[@"title"];
                if ([meta[@"author"] length] > 0) book.author = meta[@"author"];
                double dur = [meta[@"durationSeconds"] doubleValue];
                if (dur > 0.0) book.durationSeconds = dur;
                NSInteger chapterCount = [meta[@"chapterCount"] integerValue];
                if (chapterCount > 0) book.totalPages = chapterCount;
            }
            if (artworkData.length > 0) {
                coverImg = K93DownsampleImageData(artworkData, thumbSize);
            }
        }
    }

    /* Folder fallback: if a book has no embedded series metadata and lives in a subfolder, derive series from leaf folder. */
    if (book.seriesName.length == 0 && relFolder.length > 0) {
        NSString *leaf = relFolder.lastPathComponent;
        if (leaf.length > 0 && ![leaf hasPrefix:@"."]) {
            book.seriesName = leaf;
        }
    }

    if (coverImg != nil && book.partialMD5.length > 0) {
        book.coverCachePath = [self writeCoverThumbnailImage:coverImg forMD5:book.partialMD5];
    }

    @synchronized(self.coverMissPaths) {
        [self.coverMissPaths removeObject:filePath];
    }
    [self.coverCache removeObjectForKey:filePath];
    if (existing != nil && existing.bookId > 0) {
        [self.database invalidateChapterCacheForBookId:existing.bookId];
    }

    return [self.database upsertBook:book];
}

- (void)collectBookPathsInDirectory:(NSString *)dir
                              depth:(NSInteger)depth
                        fileManager:(NSFileManager *)fm
                           registry:(K93ModuleRegistry *)registry
                                out:(NSMutableArray<NSString *> *)outPaths {
    if (depth > 4) return;
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *entry in entries) {
        if ([entry hasPrefix:@"."]) continue;
        if (depth == 0 && [entry isEqualToString:@"Inbox"]) continue;
        NSString *fullPath = [dir stringByAppendingPathComponent:entry];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:fullPath isDirectory:&isDir]) continue;
        if (isDir) {
            [self collectBookPathsInDirectory:fullPath depth:(depth + 1) fileManager:fm registry:registry out:outPaths];
            continue;
        }
        K93BookFormat fmt = K93BookFormatFromPath(fullPath);
        if (fmt == K93BookFormatUnknown) continue;
        if (![registry isBookFormatEnabled:fmt]) continue;
        [outPaths addObject:fullPath];
    }
}

- (NSArray<K93Book *> *)scanLibrary {
    [self ensureDirectoriesExist];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSArray<K93Book *> *existingBooks = [self.database allBooksSortedBy:K93SortOrderRecent searchQuery:nil];
    NSMutableDictionary<NSString *, K93Book *> *existingByPath = [NSMutableDictionary dictionary];
    for (K93Book *b in existingBooks) {
        if (b.filePath.length > 0) {
            existingByPath[b.filePath] = b;
        }
    }

    NSMutableArray<NSString *> *discoveredPaths = [NSMutableArray array];
    K93ModuleRegistry *registry = [K93ModuleRegistry sharedRegistry];
    [self collectBookPathsInDirectory:self.rootDirectory depth:0 fileManager:fm registry:registry out:discoveredPaths];

    NSMutableSet<NSString *> *seenPaths = [NSMutableSet setWithCapacity:discoveredPaths.count];
    BOOL changed = NO;

    for (NSString *fullPath in discoveredPaths) {
        [seenPaths addObject:fullPath];
        K93Book *prev = existingByPath[fullPath];
        K93Book *updated = [self indexFileAtPath:fullPath existing:prev];
        if (prev == nil || updated != prev) {
            changed = YES;
        }
    }

    /* Prune removed books inside rootDirectory */
    NSString *prefix = [self.rootDirectory hasSuffix:@"/"]
        ? self.rootDirectory
        : [self.rootDirectory stringByAppendingString:@"/"];
    for (K93Book *b in existingBooks) {
        if ([b.filePath hasPrefix:prefix] && ![seenPaths containsObject:b.filePath]) {
            if (![fm fileExistsAtPath:b.filePath]) {
                [self.database deleteBookWithId:b.bookId];
                changed = YES;
            }
        }
    }

    if (changed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                                object:self];
        });
    }

    return [self booksSortedBy:K93SortOrderRecent searchQuery:nil];
}

- (void)scanLibraryAsyncWithCompletion:(void (^)(NSArray<K93Book *> *books))completion {
    dispatch_async(self.scanQueue, ^{
        NSArray<K93Book *> *books = [self scanLibrary];
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(books);
            });
        }
    });
}

- (NSArray<K93Book *> *)booksSortedBy:(K93SortOrder)sortOrder searchQuery:(NSString *)query {
    NSArray<K93Book *> *all = [self.database allBooksSortedBy:sortOrder searchQuery:query];
    K93ModuleRegistry *registry = [K93ModuleRegistry sharedRegistry];
    NSMutableArray<K93Book *> *filtered = [NSMutableArray arrayWithCapacity:all.count];
    for (K93Book *b in all) {
        if ([registry isBookFormatEnabled:b.format]) {
            [filtered addObject:b];
        }
    }
    return filtered;
}

- (NSArray<K93Book *> *)allBooksIncludingDisabledSortedBy:(K93SortOrder)sortOrder searchQuery:(NSString *)query {
    return [self.database allBooksSortedBy:sortOrder searchQuery:query];
}

- (K93Book *)importFileAtPath:(NSString *)sourcePath moveFile:(BOOL)moveFile error:(NSError **)error {
    K93BookFormat fmt = K93BookFormatFromPath(sourcePath);
    if (sourcePath.length == 0 || fmt == K93BookFormatUnknown) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93LibraryManager"
                                         code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Unsupported book format" }];
        }
        return nil;
    }
    if (![[K93ModuleRegistry sharedRegistry] isBookFormatEnabled:fmt]) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93LibraryManager"
                                         code:2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Format module is disabled" }];
        }
        return nil;
    }

    [self ensureDirectoriesExist];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSString *baseName = sourcePath.lastPathComponent;
    NSString *destPath = [self.rootDirectory stringByAppendingPathComponent:baseName];

    /* If source is already inside rootDirectory at destPath, just refresh */
    if ([sourcePath.stringByStandardizingPath isEqualToString:destPath.stringByStandardizingPath]) {
        return [self refreshBookAtPath:destPath];
    }

    /* Deduplicate filename if needed (preserving compound .fb2.zip extension) */
    NSString *stem = nil;
    NSString *ext = nil;
    if ([baseName.lowercaseString hasSuffix:@".fb2.zip"]) {
        stem = [baseName substringToIndex:(baseName.length - 8)];
        ext = [baseName substringFromIndex:(baseName.length - 7)]; /* "fb2.zip" */
    } else {
        stem = [baseName stringByDeletingPathExtension];
        ext = [baseName pathExtension];
    }
    NSInteger suffix = 2;
    while ([fm fileExistsAtPath:destPath]) {
        NSString *alt = [NSString stringWithFormat:@"%@-%ld.%@", stem, (long)suffix, ext];
        destPath = [self.rootDirectory stringByAppendingPathComponent:alt];
        suffix++;
    }

    BOOL ok = NO;
    if (moveFile) {
        ok = [fm moveItemAtPath:sourcePath toPath:destPath error:error];
    } else {
        ok = [fm copyItemAtPath:sourcePath toPath:destPath error:error];
    }
    if (!ok) {
        return nil;
    }

    return [self refreshBookAtPath:destPath];
}

- (K93Book *)refreshBookAtPath:(NSString *)filePath {
    if (filePath.length == 0) return nil;
    K93Book *existing = [self.database bookForPath:filePath];
    K93Book *book = [self indexFileAtPath:filePath existing:existing];
    if (book != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                                object:self];
        });
    }
    return book;
}

- (BOOL)deleteBook:(K93Book *)book error:(NSError **)error {
    if (book == nil) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];

    if (book.filePath.length > 0 && [fm fileExistsAtPath:book.filePath]) {
        if (![fm removeItemAtPath:book.filePath error:error]) {
            return NO;
        }
    }
    if (book.coverCachePath.length > 0 && [fm fileExistsAtPath:book.coverCachePath]) {
        [fm removeItemAtPath:book.coverCachePath error:nil];
    }
    if (book.filePath.length > 0) {
        [self.coverCache removeObjectForKey:book.filePath];
    }

    BOOL ok = (book.bookId > 0)
        ? [self.database deleteBookWithId:book.bookId]
        : [self.database deleteBookAtPath:book.filePath];

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                            object:self];
    });
    return ok;
}

- (BOOL)renameBook:(K93Book *)book toTitle:(NSString *)newTitle {
    if (book == nil || book.bookId <= 0) return NO;
    BOOL ok = [self.database updateTitle:newTitle forBookId:book.bookId];
    if (ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                                object:self];
        });
    }
    return ok;
}

- (BOOL)updateReadingStatus:(K93ReadingStatus)status forBook:(K93Book *)book {
    if (book == nil || book.bookId <= 0) return NO;
    BOOL ok = [self.database updateReadingStatus:status forBookId:book.bookId];
    if (ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                                object:self];
        });
    }
    return ok;
}

- (BOOL)updateSeriesName:(NSString *)seriesName seriesIndex:(double)seriesIndex forBook:(K93Book *)book {
    if (book == nil || book.bookId <= 0) return NO;
    BOOL ok = [self.database updateSeriesName:seriesName seriesIndex:seriesIndex forBookId:book.bookId];
    if (ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                                object:self];
        });
    }
    return ok;
}

- (void)invalidateCoverCacheForBook:(K93Book *)book {
    [self invalidateCoverCacheForBook:book removeDiskFile:NO];
}

- (void)invalidateCoverCacheForBook:(K93Book *)book removeDiskFile:(BOOL)removeDisk {
    if (book == nil) return;
    if (book.filePath.length > 0) {
        [self.coverCache removeObjectForKey:book.filePath];
        @synchronized(self.coverMissPaths) {
            [self.coverMissPaths removeObject:book.filePath];
        }
    }
    [[K93BookCoverGenerator sharedGenerator] evictCoverForBook:book];

    if (removeDisk) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if (book.coverCachePath.length > 0 && [fm fileExistsAtPath:book.coverCachePath]) {
            [fm removeItemAtPath:book.coverCachePath error:nil];
        }
        if (book.partialMD5.length > 0) {
            NSString *md5Path = [self.coversDirectory stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"%@.jpg", book.partialMD5]];
            if ([fm fileExistsAtPath:md5Path]) {
                [fm removeItemAtPath:md5Path error:nil];
            }
        }
        if (book.bookId > 0) {
            NSString *idPath = [self.coversDirectory stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"book_%lld.jpg", book.bookId]];
            if ([fm fileExistsAtPath:idPath]) {
                [fm removeItemAtPath:idPath error:nil];
            }
            [self.database updateCoverCachePath:@"" forBookId:book.bookId];
        }
        book.coverCachePath = @"";
    }
}

- (BOOL)saveCustomCoverData:(NSData *)imageData forBook:(K93Book *)book {
    if (imageData.length == 0 || book == nil || book.bookId <= 0) return NO;
    [self ensureDirectoriesExist];

    UIImage *crisp = K93DecodeCoverImageData(imageData, kK93DiskCoverMaxHeight);
    if (crisp == nil) return NO;

    NSData *jpeg = UIImageJPEGRepresentation(crisp, 0.86);
    if (jpeg.length == 0) return NO;

    NSString *stem = (book.partialMD5.length == 32)
        ? book.partialMD5
        : [NSString stringWithFormat:@"book_%lld", book.bookId];
    NSString *newPath = [self.coversDirectory stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"%@.jpg", stem]];

    NSString *oldPath = book.coverCachePath;
    if (![jpeg writeToFile:newPath atomically:YES]) {
        return NO;
    }
    if (oldPath.length > 0 && ![oldPath isEqualToString:newPath]) {
        NSString *stdOld = oldPath.stringByStandardizingPath;
        NSString *stdCovers = self.coversDirectory.stringByStandardizingPath;
        if ([stdOld hasPrefix:stdCovers]) {
            [[NSFileManager defaultManager] removeItemAtPath:oldPath error:nil];
        }
    }

    [self.database updateCoverCachePath:newPath forBookId:book.bookId];
    book.coverCachePath = newPath;
    [self invalidateCoverCacheForBook:book removeDiskFile:NO];

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                            object:self];
    });
    return YES;
}

- (int64_t)coverCacheBytesForBook:(K93Book *)book {
    if (book == nil) return 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *path = book.coverCachePath;
    if (path.length == 0 && book.partialMD5.length > 0) {
        path = [self.coversDirectory stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@.jpg", book.partialMD5]];
    }
    if (path.length == 0 || ![fm fileExistsAtPath:path]) {
        if (book.bookId > 0) {
            NSString *alt = [self.coversDirectory stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"book_%lld.jpg", book.bookId]];
            if ([fm fileExistsAtPath:alt]) {
                path = alt;
            }
        }
    }
    if (path.length == 0 || ![fm fileExistsAtPath:path]) return 0;
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    return [attrs[NSFileSize] longLongValue];
}

- (BOOL)clearCacheForBook:(K93Book *)book {
    if (book == nil) return NO;
    [self invalidateCoverCacheForBook:book removeDiskFile:YES];
    if (book.bookId > 0) {
        [self.database invalidateChapterCacheForBookId:book.bookId];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                            object:self];
    });
    return YES;
}

- (BOOL)resetProgressForBook:(K93Book *)book {
    return [self resetProgressForBook:book alsoResetStats:NO];
}

- (BOOL)resetProgressForBook:(K93Book *)book alsoResetStats:(BOOL)resetStats {
    if (book == nil || book.bookId <= 0) return NO;
    BOOL ok = [self.database resetProgressForBookId:book.bookId alsoResetStats:resetStats];
    if (ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                                object:self];
        });
    }
    return ok;
}

- (UIImage *)coverImageForBook:(K93Book *)book targetSize:(CGSize)targetSize {
    if (book == nil || book.filePath.length == 0) return nil;

    CGFloat screenScale = [UIScreen mainScreen].scale;
    if (screenScale < 1.0) screenScale = 1.0;
    if (screenScale > 2.0) screenScale = 2.0;
    CGFloat desiredMaxDim = ceil(fmax(targetSize.width, targetSize.height) * screenScale);
    if (desiredMaxDim < kK93MemoryCoverMinMaxDim) desiredMaxDim = kK93MemoryCoverMinMaxDim;
    if (desiredMaxDim > kK93MemoryCoverMaxDim) desiredMaxDim = kK93MemoryCoverMaxDim;

    NSString *cacheKey = book.filePath;
    UIImage *cached = [self.coverCache objectForKey:cacheKey];
    if (cached != nil) {
        return cached;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *diskPath = book.coverCachePath;
    if (diskPath.length == 0 && book.partialMD5.length > 0) {
        diskPath = [self.coversDirectory stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"%@.jpg", book.partialMD5]];
    }

    UIImage *img = nil;
    if (diskPath.length > 0 && [fm fileExistsAtPath:diskPath]) {
        NSData *jpeg = [NSData dataWithContentsOfFile:diskPath];
        if (jpeg.length > 0) {
            img = K93DecodeCoverImageData(jpeg, desiredMaxDim);
        }
    }

    if (img == nil) {
        if (![[K93ModuleRegistry sharedRegistry] isBookFormatEnabled:book.format]) {
            return nil;
        }
        CGSize thumbSize = CGSizeMake(kK93DiskCoverMaxWidth, kK93DiskCoverMaxHeight);

        @autoreleasepool {
            if (book.format == K93BookFormatEPUB) {
                NSData *coverData = nil;
                [K93EPUBParser extractMetadataAtPath:book.filePath coverData:&coverData];
                if (coverData.length > 0) {
                    img = K93DownsampleImageData(coverData, thumbSize);
                }
            } else if (book.format == K93BookFormatPDF) {
                K93PDFDocument *pdf = [[K93PDFDocument alloc] initWithFilePath:book.filePath];
                img = [pdf thumbnailForCoverSize:thumbSize];
            } else if (book.format == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
                K93DjVuDocument *djvu = [[K93DjVuDocument alloc] initWithFilePath:book.filePath];
                img = [djvu thumbnailForCoverSize:thumbSize];
#endif
            } else if (book.format == K93BookFormatFB2) {
                NSData *coverData = nil;
                [K93FB2Parser extractMetadataAtPath:book.filePath coverData:&coverData];
                if (coverData.length > 0) {
                    img = K93DownsampleImageData(coverData, thumbSize);
                }
            } else if (book.format == K93BookFormatMOBI) {
                NSData *coverData = nil;
                [K93MOBIParser extractMetadataAtPath:book.filePath coverData:&coverData];
                if (coverData.length > 0) {
                    img = K93DownsampleImageData(coverData, thumbSize);
                }
            } else if (book.format == K93BookFormatDOCX) {
                NSData *coverData = nil;
                [K93DOCXParser extractMetadataAtPath:book.filePath coverData:&coverData];
                if (coverData.length > 0) {
                    img = K93DownsampleImageData(coverData, thumbSize);
                }
            } else if (book.format == K93BookFormatCBZ) {
                K93CBZDocument *cbz = [[K93CBZDocument alloc] initWithFilePath:book.filePath];
                img = [cbz thumbnailForCoverSize:thumbSize];
            } else if (K93BookFormatIsAudiobook(book.format)) {
                NSData *artworkData = nil;
                [K93AudiobookDocument extractMetadataAtPath:book.filePath artworkData:&artworkData];
                if (artworkData.length > 0) {
                    img = K93DownsampleImageData(artworkData, thumbSize);
                }
            }
        }

        if (img != nil && book.partialMD5.length > 0) {
            NSString *written = [self writeCoverThumbnailImage:img forMD5:book.partialMD5];
            if (written.length > 0 && book.bookId > 0) {
                [self.database updateCoverCachePath:written forBookId:book.bookId];
            }
        }
    }

    if (img != nil) {
        NSUInteger cost = (NSUInteger)(img.size.width * img.scale * img.size.height * img.scale * 4.0);
        [self.coverCache setObject:img forKey:cacheKey cost:cost];
    } else {
        @synchronized(self.coverMissPaths) {
            [self.coverMissPaths addObject:cacheKey];
        }
    }
    return img;
}

- (UIImage *)cachedCoverImageForBook:(K93Book *)book {
    if (book == nil || book.filePath.length == 0) return nil;
    return [self.coverCache objectForKey:book.filePath];
}

- (BOOL)isKnownCoverMissForBook:(K93Book *)book {
    if (book == nil || book.filePath.length == 0) return YES;
    @synchronized(self.coverMissPaths) {
        return [self.coverMissPaths containsObject:book.filePath];
    }
}

- (void)coverImageForBook:(K93Book *)book
               targetSize:(CGSize)targetSize
               completion:(void (^)(UIImage *image))completion {
    if (!completion) return;
    if (book == nil || book.filePath.length == 0) {
        if ([NSThread isMainThread]) {
            completion(nil);
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        }
        return;
    }

    NSString *cacheKey = book.filePath;
    UIImage *cached = [self.coverCache objectForKey:cacheKey];
    if (cached != nil) {
        if ([NSThread isMainThread]) {
            completion(cached);
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(cached); });
        }
        return;
    }

    BOOL knownMiss = NO;
    @synchronized(self.coverMissPaths) {
        knownMiss = [self.coverMissPaths containsObject:cacheKey];
    }
    if (knownMiss) {
        if ([NSThread isMainThread]) {
            completion(nil);
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        }
        return;
    }

    K93Book *bookCopy = [book copy];
    dispatch_async(self.coverQueue, ^{
        @autoreleasepool {
            UIImage *img = [self coverImageForBook:bookCopy targetSize:targetSize];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(img);
            });
        }
    });
}

@end
