#import <Foundation/Foundation.h>
#import "K93BookModel.h"

FOUNDATION_EXPORT NSString *const K93DefaultDatabasePath;

/*
 * Thread-safe SQLite3 persistence layer backed by a dedicated serial dispatch queue.
 * Defaults to /var/mobile/Documents/K93Reader/library.sqlite; supports custom paths
 * for unit tests and on-device --self-test runs.
 */
@interface K93Database : NSObject

@property (nonatomic, readonly, copy) NSString *databasePath;
@property (nonatomic, readonly) NSInteger schemaVersion;

+ (instancetype)sharedDatabase;
- (instancetype)initWithPath:(NSString *)dbPath error:(NSError **)error;
- (void)close;

#pragma mark - Books
- (K93Book *)upsertBook:(K93Book *)book;
- (K93Book *)bookForPath:(NSString *)filePath;
- (K93Book *)bookForId:(int64_t)bookId;
- (NSArray<K93Book *> *)allBooksSortedBy:(K93SortOrder)sortOrder searchQuery:(NSString *)query;
- (BOOL)updateProgressForBookId:(int64_t)bookId
                    currentPage:(NSInteger)currentPage
                     totalPages:(NSInteger)totalPages
                 currentChapter:(NSInteger)currentChapter
                     charOffset:(NSInteger)charOffset
                       progress:(double)progress;
- (BOOL)updateCoverCachePath:(NSString *)coverPath forBookId:(int64_t)bookId;
- (BOOL)updateTitle:(NSString *)title forBookId:(int64_t)bookId;
- (BOOL)resetProgressForBookId:(int64_t)bookId;
- (BOOL)deleteBookWithId:(int64_t)bookId;
- (BOOL)deleteBookAtPath:(NSString *)filePath;

#pragma mark - Bookmarks
- (K93Bookmark *)addBookmark:(K93Bookmark *)bookmark;
- (NSArray<K93Bookmark *> *)bookmarksForBookId:(int64_t)bookId;
- (BOOL)deleteBookmarkWithId:(int64_t)bookmarkId;

#pragma mark - Highlights
- (K93Highlight *)addHighlight:(K93Highlight *)highlight;
- (BOOL)updateHighlightNote:(NSString *)note forHighlightId:(int64_t)highlightId;
- (NSArray<K93Highlight *> *)highlightsForBookId:(int64_t)bookId;
- (BOOL)deleteHighlightWithId:(int64_t)highlightId;

#pragma mark - Per-Book Settings
- (K93BookSettings *)settingsForBookId:(int64_t)bookId;
- (BOOL)saveSettings:(K93BookSettings *)settings;

#pragma mark - Chapter Pagination Cache (Schema v2)
- (K93ChapterCacheEntry *)chapterCacheForBookId:(int64_t)bookId
                                      fileMtime:(double)fileMtime
                                       fileSize:(int64_t)fileSize
                                        fontKey:(NSString *)fontKey
                                    viewportKey:(NSString *)viewportKey;
- (BOOL)upsertChapterCache:(K93ChapterCacheEntry *)entry;
- (BOOL)invalidateChapterCacheForBookId:(int64_t)bookId;
- (BOOL)clearChapterCache;
- (NSInteger)chapterCacheCount;

@end
