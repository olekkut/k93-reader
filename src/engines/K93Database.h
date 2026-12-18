#import <Foundation/Foundation.h>
#import "K93BookModel.h"
#import "K93SQLiteSchema.h"
#import "K93InkCore.h"

FOUNDATION_EXPORT NSString *const K93DefaultDatabasePath;

@interface K93DictionaryCacheRecord : NSObject <NSCopying>
@property (nonatomic, copy) NSString *word;
@property (nonatomic, copy) NSString *lang;
@property (nonatomic, copy) NSString *phonetic;
@property (nonatomic, copy) NSString *definitionsJSON;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, assign) double updatedAt;
@end

@interface K93PageDrawing : NSObject <NSCopying>
@property (nonatomic, assign) int64_t drawingId;
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, assign) K93InkToolType tool;
@property (nonatomic, assign) uint32_t colorARGB;
@property (nonatomic, assign) CGFloat widthNorm;
@property (nonatomic, assign) CGFloat bboxMinX;
@property (nonatomic, assign) CGFloat bboxMinY;
@property (nonatomic, assign) CGFloat bboxMaxX;
@property (nonatomic, assign) CGFloat bboxMaxY;
@property (nonatomic, copy) NSData *pointsBlob;
@property (nonatomic, assign) double createdAt;
@property (nonatomic, assign) double updatedAt;

- (NSDictionary *)toJSONDictionary;
+ (instancetype)drawingFromJSONDictionary:(NSDictionary *)dict
                            defaultBookId:(int64_t)defaultBookId
                         defaultPageIndex:(NSInteger)defaultPageIndex;

/* Bridges to C99 K93InkStrokeData (fillCStrokeData: heap-allocates outStroke->blob; caller frees via k93_ink_stroke_free_members). */
- (BOOL)fillCStrokeData:(K93InkStrokeData *)outStroke;
+ (instancetype)drawingFromCStrokeData:(const K93InkStrokeData *)stroke;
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
- (void)releaseMemory;

#pragma mark - Books
- (K93Book *)upsertBook:(K93Book *)book;
- (K93Book *)bookForPath:(NSString *)filePath;
- (K93Book *)bookForId:(int64_t)bookId;
- (K93Book *)bookForPartialMD5:(NSString *)partialMD5;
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
- (BOOL)updateSeriesName:(NSString *)seriesName seriesIndex:(double)seriesIndex forBookId:(int64_t)bookId;
- (BOOL)updateReadingStatus:(K93ReadingStatus)status forBookId:(int64_t)bookId;
- (BOOL)updateTags:(NSString *)tags forBookId:(int64_t)bookId;
- (BOOL)updateFolderRelPath:(NSString *)folderRelPath forBookId:(int64_t)bookId;
- (NSArray<K93Book *> *)booksInSeries:(NSString *)seriesName;
- (NSArray<NSString *> *)allSeriesNames;
- (NSArray<NSString *> *)allFolderRelPaths;
- (BOOL)resetProgressForBookId:(int64_t)bookId;
- (BOOL)resetProgressForBookId:(int64_t)bookId alsoResetStats:(BOOL)resetStats;
- (BOOL)resetProgressForBook:(int64_t)bookId alsoResetStats:(BOOL)resetStats;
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

#pragma mark - PDF / DjVu Study Settings Helpers (Schema v5)
- (BOOL)updatePDFCropMode:(NSInteger)cropMode
                  oddCrop:(NSString *)oddCrop
                 evenCrop:(NSString *)evenCrop
                forBookId:(int64_t)bookId;
- (BOOL)updateArticleFlow:(K93ArticleFlowMode)articleFlow
                 zoomLock:(BOOL)zoomLock
                forBookId:(int64_t)bookId;
- (BOOL)updateScanContrast:(CGFloat)scanContrast
                 whiteClip:(NSInteger)scanWhiteClip
               inkBoldness:(K93InkBoldnessMode)inkBoldness
                 forBookId:(int64_t)bookId;
- (BOOL)resetPDFStudySettingsForBookId:(int64_t)bookId;

#pragma mark - Collections (Schema v5)
- (K93Collection *)createCollectionWithName:(NSString *)name;
- (BOOL)renameCollectionId:(int64_t)collectionId toName:(NSString *)name;
- (BOOL)deleteCollectionWithId:(int64_t)collectionId;
- (NSArray<K93Collection *> *)allCollections;
- (NSArray<NSString *> *)allCollectionNames;
- (BOOL)addBookId:(int64_t)bookId toCollectionId:(int64_t)collectionId;
- (BOOL)removeBookId:(int64_t)bookId fromCollectionId:(int64_t)collectionId;
- (NSArray<K93Book *> *)booksInCollectionId:(int64_t)collectionId;
- (NSArray<K93Collection *> *)collectionsForBookId:(int64_t)bookId;

#pragma mark - Custom Fonts (Schema v5)
- (K93CustomFontRecord *)upsertCustomFont:(K93CustomFontRecord *)record;
- (NSArray<K93CustomFontRecord *> *)allCustomFonts;
- (NSArray<K93CustomFontRecord *> *)customFontsForFamilyName:(NSString *)familyName;
- (K93CustomFontRecord *)customFontForId:(int64_t)fontId;
- (K93CustomFontRecord *)customFontForPostscriptName:(NSString *)postscriptName;
- (BOOL)deleteCustomFontWithId:(int64_t)fontId;
- (BOOL)deleteCustomFontAtPath:(NSString *)filePath;

#pragma mark - Hybrid FTS4 Search (Schema v5)
- (BOOL)reindexLibraryFTSForBookId:(int64_t)bookId;
- (BOOL)rebuildAllLibraryFTS;
- (BOOL)deleteLibraryFTSForBookId:(int64_t)bookId;
- (NSArray<K93LibraryFTSHit *> *)searchLibraryFTS:(NSString *)query limit:(NSInteger)limit;
- (NSArray<NSNumber *> *)searchBookIdsMatchingFTS:(NSString *)query;

- (BOOL)purgeActiveBookFTS;
- (BOOL)indexActiveBookChapter:(NSInteger)chapterIndex plainText:(NSString *)plainText;
- (BOOL)indexActiveBookChapters:(NSArray<NSString *> *)chapterTexts;
- (NSArray<K93ActiveBookFTSHit *> *)searchActiveBookFTS:(NSString *)query limit:(NSInteger)limit;
- (NSInteger)activeBookFTSCount;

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

#pragma mark - Typography, Hyphenation & Audiobook Pairing (Schema v6)
- (BOOL)updateTypographySettingsForBookId:(int64_t)bookId
                       hyphenationEnabled:(BOOL)hyphenationEnabled
                  overridePublisherStyles:(BOOL)overridePublisherStyles
                         paragraphSpacing:(CGFloat)paragraphSpacing
                          firstLineIndent:(CGFloat)firstLineIndent;
- (BOOL)updatePairedAudioBookId:(int64_t)audioBookId forBookId:(int64_t)bookId;
- (BOOL)setPairedAudioBookId:(int64_t)audioBookId forBookId:(int64_t)bookId;
- (int64_t)pairedAudioBookIdForBookId:(int64_t)bookId;
- (K93Book *)bookPairedWithAudioBookId:(int64_t)audioBookId;

#pragma mark - Custom OPDS Feeds (Schema v6)
- (NSArray<K93CustomOPDSFeed *> *)allCustomOPDSFeeds;
- (K93CustomOPDSFeed *)addCustomOPDSFeedWithTitle:(NSString *)title url:(NSString *)url;
- (BOOL)deleteCustomOPDSFeedWithId:(int64_t)feedId;
- (BOOL)deleteCustomOPDSFeedWithURL:(NSString *)url;

#pragma mark - Batch Book Updates (v0.7.0)
/*
 * Updates all books in bookIds inside a single SQLite transaction.
 * - seriesName: non-nil sets series_name (empty string clears); nil leaves unchanged.
 * - readingStatus: non-nil NSNumber(K93ReadingStatus) sets reading_status; nil leaves unchanged.
 * - collectionName: non-nil non-empty creates (if needed) and adds all books to that collection; nil leaves unchanged.
 * Returns count of books updated, or -1 on error/empty bookIds.
 */
- (NSInteger)batchUpdateBookIds:(NSArray<NSNumber *> *)bookIds
                     seriesName:(NSString *)seriesName
                  readingStatus:(NSNumber *)readingStatus
                 collectionName:(NSString *)collectionName;
- (NSInteger)batchUpdateBookIds:(NSArray<NSNumber *> *)bookIds
                     seriesName:(NSString *)seriesName
                  readingStatus:(NSNumber *)readingStatus
                 collectionName:(NSString *)collectionName
        resetProgressWhenUnread:(BOOL)resetProgressWhenUnread
                 alsoResetStats:(BOOL)alsoResetStats;

#pragma mark - Reading Telemetry & 90-Day Stats (Schema v6 / v0.8.0)
- (BOOL)insertPageStatEntries:(const K93PageStatEntry *)entries count:(NSUInteger)count;
- (BOOL)insertPageStatForBookId:(int64_t)bookId
                           page:(NSInteger)page
                        startTs:(int64_t)startTs
                      durationS:(NSInteger)durationS
                     totalPages:(NSInteger)totalPages;
- (K93ReadingStatsSummary *)readingStatsSummaryAsOf:(int64_t)referenceTimestamp;
- (K93ReadingStatsSummary *)readingStatsSummary;
- (NSArray<K93DailyReadingBucket *> *)dailyReadingStatEntriesWithLimit:(NSInteger)limit;
- (NSInteger)pageStatRowCount;
- (BOOL)clearPageStats;
- (BOOL)resetAllReadingStats;
- (BOOL)resetReadingStatsForBookId:(int64_t)bookId;
- (BOOL)deleteReadingStatsForISODate:(NSString *)isoDate;

#pragma mark - Vector Ink Page Drawings (Schema v7 / v1.0.0)
- (NSArray<K93PageDrawing *> *)drawingsForBookId:(int64_t)bookId pageIndex:(NSInteger)pageIndex;
- (NSArray<K93PageDrawing *> *)allDrawingsForBookId:(int64_t)bookId;
- (NSArray<K93PageDrawing *> *)allDrawings;
- (K93PageDrawing *)drawingForId:(int64_t)drawingId;
- (K93PageDrawing *)insertDrawing:(K93PageDrawing *)drawing;
- (K93PageDrawing *)insertDrawingForBookId:(int64_t)bookId
                                 pageIndex:(NSInteger)pageIndex
                                      tool:(K93InkToolType)tool
                                 colorARGB:(uint32_t)colorARGB
                                 widthNorm:(CGFloat)widthNorm
                                pointsBlob:(NSData *)pointsBlob;
- (BOOL)deleteDrawingWithId:(int64_t)drawingId;
- (BOOL)deleteDrawingWithId:(int64_t)drawingId forBookId:(int64_t)bookId;
- (BOOL)clearDrawingsForBookId:(int64_t)bookId pageIndex:(NSInteger)pageIndex;
- (BOOL)clearAllDrawingsForBookId:(int64_t)bookId;
- (NSInteger)drawingCountForBookId:(int64_t)bookId pageIndex:(NSInteger)pageIndex;

/* JSON serialization/deserialization helpers for backups & Web Server API */
+ (NSData *)serializeDrawingsToJSONData:(NSArray<K93PageDrawing *> *)drawings;
+ (NSString *)serializeDrawingsToJSONString:(NSArray<K93PageDrawing *> *)drawings;
+ (NSArray<K93PageDrawing *> *)deserializeDrawingsFromJSONData:(NSData *)jsonData
                                                 defaultBookId:(int64_t)defaultBookId;
+ (NSArray<K93PageDrawing *> *)deserializeDrawingsFromJSONString:(NSString *)jsonString
                                                   defaultBookId:(int64_t)defaultBookId;

@end
