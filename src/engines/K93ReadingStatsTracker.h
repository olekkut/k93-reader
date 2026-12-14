#import <Foundation/Foundation.h>

@class K93Database;

/*
 * Debounced zero-cloud page-dwell reading telemetry tracker.
 * - Lightweight in-memory ring buffer (max 64 entries, < 4 KB RAM).
 * - Ignores rapid page flips (< 1s) and caps single-page dwell at 120s.
 * - Flushes in a single SQLite transaction every 50 page turns, on reader close,
 *   and automatically on K93MemoryCoordinator Tier 1 (background / memory cleanup).
 */
@interface K93ReadingStatsTracker : NSObject

+ (instancetype)sharedTracker;
+ (void)flushSharedTrackerIfInitialized;

- (instancetype)initWithDatabase:(K93Database *)database;

@property (nonatomic, readonly) NSUInteger pendingEntryCount;
@property (nonatomic, readonly) NSUInteger residentBytes;
@property (nonatomic, readonly) BOOL isTrackingPage;
@property (nonatomic, readonly) int64_t activeBookId;
@property (nonatomic, readonly) NSInteger activePage;

- (void)beginPage:(NSInteger)page totalPages:(NSInteger)totalPages forBookId:(int64_t)bookId;
- (void)beginPage:(NSInteger)page
       totalPages:(NSInteger)totalPages
        forBookId:(int64_t)bookId
        timestamp:(int64_t)unixTimestamp;

- (void)endCurrentPage;
- (void)endCurrentPageAtTimestamp:(int64_t)unixTimestamp;

- (BOOL)endCurrentPageAndFlush:(BOOL)forceFlush;
- (BOOL)endCurrentPageAtTimestamp:(int64_t)unixTimestamp flush:(BOOL)forceFlush;

- (BOOL)flush;
- (BOOL)handleBackgroundOrMemoryCleanup;

@end
