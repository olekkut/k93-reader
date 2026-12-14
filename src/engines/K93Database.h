#import <Foundation/Foundation.h>
#import "K93BookModel.h"

FOUNDATION_EXPORT NSString *const K93DefaultDatabasePath;

@interface K93DictionaryCacheRecord : NSObject <NSCopying>
@property (nonatomic, copy) NSString *word;
@property (nonatomic, copy) NSString *lang;
@property (nonatomic, copy) NSString *phonetic;
@property (nonatomic, copy) NSString *definitionsJSON;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, assign) double updatedAt;
@end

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
- (BOOL)checkpointWAL;
- (BOOL)reloadFromDiskWithError:(NSError **)error;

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
- (BOOL)updateTitle:(NSString *)title author:(NSString *)author forBookId:(int64_t)bookId;
- (BOOL)resetProgressForBookId:(int64_t)bookId;
- (BOOL)deleteBookWithId:(int64_t)bookId;
- (BOOL)deleteBookAtPath:(NSString *)filePath;

#pragma mark - Audiobook Progress, Speed & Audio Notes (Schema v3/v4)
- (BOOL)updateAudiobookDuration:(double)durationSeconds forBookId:(int64_t)bookId;
- (BOOL)updateAudiobookPosition:(double)positionSeconds
                       duration:(double)durationSeconds
                 currentChapter:(NSInteger)currentChapter
                       progress:(double)progress
                      forBookId:(int64_t)bookId;
- (BOOL)readAudiobookPosition:(double *)outPositionSeconds
                     duration:(double *)outDurationSeconds
                    forBookId:(int64_t)bookId;
- (BOOL)updateAudiobookPlaybackRate:(double)playbackRate forBookId:(int64_t)bookId;
- (double)audiobookPlaybackRateForBookId:(int64_t)bookId;

- (K93AudioNote *)addAudioNote:(K93AudioNote *)audioNote;
- (BOOL)updateAudioNoteText:(NSString *)note forAudioNoteId:(int64_t)audioNoteId;
- (NSArray<K93AudioNote *> *)audioNotesForBookId:(int64_t)bookId;
- (NSArray<K93AudioNote *> *)allAudioNotes;
- (BOOL)deleteAudioNoteWithId:(int64_t)audioNoteId;

- (K93Bookmark *)upsertRollingSleepBookmarkForBookId:(int64_t)bookId
                                    timestampSeconds:(double)timestampSeconds
                                        chapterIndex:(NSInteger)chapterIndex
                                             excerpt:(NSString *)excerpt;

#pragma mark - Atomic Hot Backup, Safe WAL Restore & Study Export Queries (v0.5.0)
- (BOOL)backupDatabaseToPath:(NSString *)destPath error:(NSError **)error;
- (BOOL)restoreDatabaseFromPath:(NSString *)srcPath error:(NSError **)error;
- (NSArray<K93ExportableNote *> *)allExportableNotesAndHighlights;
- (NSArray<K93ExportableNote *> *)exportableNotesAndHighlightsForBookId:(int64_t)bookId;

#pragma mark - Bookmarks
- (K93Bookmark *)addBookmark:(K93Bookmark *)bookmark;
- (NSArray<K93Bookmark *> *)bookmarksForBookId:(int64_t)bookId;
- (NSArray<K93Bookmark *> *)allBookmarks;
- (BOOL)deleteBookmarkWithId:(int64_t)bookmarkId;

#pragma mark - Highlights
- (K93Highlight *)addHighlight:(K93Highlight *)highlight;
- (BOOL)updateHighlightNote:(NSString *)note forHighlightId:(int64_t)highlightId;
- (NSArray<K93Highlight *> *)highlightsForBookId:(int64_t)bookId;
- (NSArray<K93Highlight *> *)allHighlights;
- (BOOL)deleteHighlightWithId:(int64_t)highlightId;

#pragma mark - Per-Book Settings
- (K93BookSettings *)settingsForBookId:(int64_t)bookId;
- (BOOL)hasSavedSettingsForBookId:(int64_t)bookId;
- (BOOL)saveSettings:(K93BookSettings *)settings;
- (BOOL)deleteSettingsForBookId:(int64_t)bookId;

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

#pragma mark - Dictionary Cache (Schema v3)
- (K93DictionaryCacheRecord *)dictionaryCacheForWord:(NSString *)word lang:(NSString *)lang;
- (BOOL)upsertDictionaryCache:(K93DictionaryCacheRecord *)record;
- (BOOL)deleteDictionaryCacheForWord:(NSString *)word lang:(NSString *)lang;
- (BOOL)clearDictionaryCache;
- (NSInteger)dictionaryCacheCount;

@end
