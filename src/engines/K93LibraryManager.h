#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93Database.h"

FOUNDATION_EXPORT NSString *const K93LibraryDidChangeNotification;
FOUNDATION_EXPORT NSString *const K93DefaultLibraryDirectory;

/*
 * Manages the K93Reader book directory (/var/mobile/Documents/K93Reader/ by default),
 * scanning supported formats (EPUB, PDF, DjVu, FB2/FB2.ZIP, MOBI/PRC/AZW, RTF, HTML,
 * DOCX, CBZ, MD, TXT), metadata & cover thumbnail caching (bounded NSCache + disk
 * JPEG cache), search, sorting, import, and deletion.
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

/* Queries indexed books from SQLite sorted & filtered. */
- (NSArray<K93Book *> *)booksSortedBy:(K93SortOrder)sortOrder searchQuery:(NSString *)query;

/* Imports a book from an external path (e.g., Open In / Inbox) into rootDirectory. */
- (K93Book *)importFileAtPath:(NSString *)sourcePath moveFile:(BOOL)moveFile error:(NSError **)error;

/* Refreshes/indexes a single file already inside rootDirectory (e.g., after Wi-Fi upload or OPDS download). */
- (K93Book *)refreshBookAtPath:(NSString *)filePath;

/* Deletes book file from disk, removes cached cover JPEG, and deletes SQLite row. */
- (BOOL)deleteBook:(K93Book *)book error:(NSError **)error;

/* Returns cached or freshly extracted cover thumbnail (bounded memory & disk JPEG cache). */
- (UIImage *)coverImageForBook:(K93Book *)book targetSize:(CGSize)targetSize;

/* Flushes in-memory cover NSCache on UIApplicationDidReceiveMemoryWarningNotification. */
- (void)clearMemoryCache;

@end
