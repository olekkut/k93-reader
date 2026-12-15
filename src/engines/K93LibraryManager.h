#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93Database.h"

FOUNDATION_EXPORT NSString *const K93LibraryDidChangeNotification;
FOUNDATION_EXPORT NSString *const K93DefaultLibraryDirectory;

/*
 * Manages the K93Reader book directory (/var/mobile/Documents/K93Reader/ by default),
 * scanning enabled formats via K93ModuleRegistry (EPUB, PDF, DjVu, FB2/FB2.ZIP,
 * MOBI/PRC/AZW, RTF, HTML, DOCX, CBZ, MD, TXT, M4B/MP3 audiobooks), metadata & cover
 * thumbnail caching (bounded NSCache + disk JPEG cache), search, sorting, import, and deletion.
 */
@interface K93LibraryManager : NSObject

@property (nonatomic, readonly, copy) NSString *rootDirectory;
@property (nonatomic, readonly, copy) NSString *coversDirectory;
@property (nonatomic, readonly, strong) K93Database *database;

+ (instancetype)sharedManager;
- (instancetype)initWithRootDirectory:(NSString *)rootDir database:(K93Database *)database;

/* Ensures root and cover cache directories exist. */
- (BOOL)ensureDirectoriesExist;

/* Scans rootDirectory, indexing new/modified files and pruning removed files. */
- (NSArray<K93Book *> *)scanLibrary;
- (void)scanLibraryAsyncWithCompletion:(void (^)(NSArray<K93Book *> *books))completion;

/* Queries indexed books from SQLite sorted & filtered (respecting enabled format modules). */
- (NSArray<K93Book *> *)booksSortedBy:(K93SortOrder)sortOrder searchQuery:(NSString *)query;

/* Queries all indexed books from SQLite regardless of module toggle state. */
- (NSArray<K93Book *> *)allBooksIncludingDisabledSortedBy:(K93SortOrder)sortOrder searchQuery:(NSString *)query;

/* Imports a book from an external path (e.g., Open In / Inbox) into rootDirectory. */
- (K93Book *)importFileAtPath:(NSString *)sourcePath moveFile:(BOOL)moveFile error:(NSError **)error;

/* Refreshes/indexes a single file already inside rootDirectory (e.g., after Wi-Fi upload or OPDS download). */
- (K93Book *)refreshBookAtPath:(NSString *)filePath;

/* Deletes book file from disk, removes cached cover JPEG, and deletes SQLite row. */
- (BOOL)deleteBook:(K93Book *)book error:(NSError **)error;

/* Renames display title in SQLite and posts K93LibraryDidChangeNotification. */
- (BOOL)renameBook:(K93Book *)book toTitle:(NSString *)newTitle;

/* Updates reading status or series metadata in SQLite and notifies observers. */
- (BOOL)updateReadingStatus:(K93ReadingStatus)status forBook:(K93Book *)book;
- (BOOL)updateSeriesName:(NSString *)seriesName seriesIndex:(double)seriesIndex forBook:(K93Book *)book;

/* Invalidates cached in-memory thumbnail & miss flag (and optionally disk JPEG) for a single book. */
- (void)invalidateCoverCacheForBook:(K93Book *)book;
- (void)invalidateCoverCacheForBook:(K93Book *)book removeDiskFile:(BOOL)removeDisk;

/* Saves a crisp custom cover JPEG (up to 336x504, never upscaling), updates DB, evicts all caches, and notifies UI. */
- (BOOL)saveCustomCoverData:(NSData *)imageData forBook:(K93Book *)book;

/* Per-book cache size and single-book cache cleanup (cover JPEG + chapter_cache + RAM caches). */
- (int64_t)coverCacheBytesForBook:(K93Book *)book;
- (BOOL)clearCacheForBook:(K93Book *)book;

/* Resets reading progress (page/chapter/offset/progress/lastOpened) in SQLite. */
- (BOOL)resetProgressForBook:(K93Book *)book;
- (BOOL)resetProgressForBook:(K93Book *)book alsoResetStats:(BOOL)resetStats;

/* Returns cached or freshly extracted cover thumbnail (bounded memory & disk JPEG cache). */
- (UIImage *)coverImageForBook:(K93Book *)book targetSize:(CGSize)targetSize;

/* Non-blocking async cover fetch: serves NSCache hit immediately, else loads disk/extracts on background queue. */
- (UIImage *)cachedCoverImageForBook:(K93Book *)book;
- (UIImage *)cachedCoverImageForBook:(K93Book *)book
                     backgroundColor:(UIColor *)bgColor
                        cornerRadius:(CGFloat)cornerRadius;
- (BOOL)isKnownCoverMissForBook:(K93Book *)book;

- (void)coverImageForBook:(K93Book *)book
               targetSize:(CGSize)targetSize
               completion:(void (^)(UIImage *image))completion;

- (void)coverImageForBook:(K93Book *)book
               targetSize:(CGSize)targetSize
          backgroundColor:(UIColor *)bgColor
             cornerRadius:(CGFloat)cornerRadius
               completion:(void (^)(UIImage *image))completion;

/* Pre-clips any UIImage onto an opaque 1x BGRX buffer with rounded corners (zero per-cell FBO masks). */
+ (UIImage *)preclipImage:(UIImage *)image
                   toSize:(CGSize)size
          backgroundColor:(UIColor *)bgColor
             cornerRadius:(CGFloat)cornerRadius;

/* Trims cover NSCache cost limit (e.g. 1 MB while inside heavy document readers) or restores default 3 MB / 40 items. */
- (void)trimMemoryCacheToBytes:(NSUInteger)maxBytes;
- (void)restoreDefaultMemoryCacheLimit;

/* Flushes in-memory cover NSCache on UIApplicationDidReceiveMemoryWarningNotification. */
- (void)clearMemoryCache;

/* Clears in-memory cover NSCache, disk cover JPEGs, and SQLite chapter_cache. */
- (void)clearAllCaches;
- (void)clearThumbnailAndPaginationCaches;

/* Returns current library size, cover disk cache bytes/count, and chapter cache entry count. */
- (K93CacheStats *)cacheStats;

@end
