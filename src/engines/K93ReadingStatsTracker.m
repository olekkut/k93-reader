#import "K93ReadingStatsTracker.h"
#import "K93Database.h"
#import "K93SQLiteSchema.h"
#import "K93MemoryCoordinator.h"

#include <string.h>
#include <time.h>

static K93ReadingStatsTracker *gK93SharedReadingStatsTracker = nil;

@interface K93ReadingStatsTracker () {
    NSLock *_lock;
    K93Database *_database;
    K93PageStatRing _ring;
}
@end

@implementation K93ReadingStatsTracker

+ (instancetype)sharedTracker {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gK93SharedReadingStatsTracker = [[K93ReadingStatsTracker alloc] initWithDatabase:[K93Database sharedDatabase]];
    });
    return gK93SharedReadingStatsTracker;
}

+ (void)flushSharedTrackerIfInitialized {
    K93ReadingStatsTracker *tracker = gK93SharedReadingStatsTracker;
    if (tracker != nil) {
        [tracker handleBackgroundOrMemoryCleanup];
    }
}

- (instancetype)init {
    return [self initWithDatabase:[K93Database sharedDatabase]];
}

- (instancetype)initWithDatabase:(K93Database *)database {
    self = [super init];
    if (self) {
        _lock = [[NSLock alloc] init];
        _database = database;
        k93_stat_ring_init(&_ring);

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(onMemoryCoordinatorTier:)
                                                     name:K93MemoryCoordinatorDidTriggerTierNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)onMemoryCoordinatorTier:(NSNotification *)note {
    NSNumber *tierNum = note.userInfo[K93MemoryCoordinatorTierKey];
    K93MemoryTier tier = (K93MemoryTier)tierNum.integerValue;
    if (tier >= K93MemoryTier1) {
        [self handleBackgroundOrMemoryCleanup];
    }
}

- (NSUInteger)pendingEntryCount {
    [_lock lock];
    NSUInteger c = (NSUInteger)_ring.count;
    [_lock unlock];
    return c;
}

- (NSUInteger)residentBytes {
    return (NSUInteger)sizeof(K93PageStatRing);
}

- (BOOL)isTrackingPage {
    [_lock lock];
    BOOL active = (_ring.active != 0);
    [_lock unlock];
    return active;
}

- (int64_t)activeBookId {
    [_lock lock];
    int64_t bid = _ring.active ? _ring.active_book_id : 0;
    [_lock unlock];
    return bid;
}

- (NSInteger)activePage {
    [_lock lock];
    NSInteger pg = _ring.active ? (NSInteger)_ring.active_page : 0;
    [_lock unlock];
    return pg;
}

- (void)beginPage:(NSInteger)page totalPages:(NSInteger)totalPages forBookId:(int64_t)bookId {
    [self beginPage:page totalPages:totalPages forBookId:bookId timestamp:(int64_t)time(NULL)];
}

- (void)beginPage:(NSInteger)page
       totalPages:(NSInteger)totalPages
        forBookId:(int64_t)bookId
        timestamp:(int64_t)unixTimestamp {
    if (bookId <= 0) {
        return;
    }
    int64_t ts = (unixTimestamp > 0) ? unixTimestamp : (int64_t)time(NULL);
    int shouldFlush = 0;

    [_lock lock];
    shouldFlush = k93_stat_ring_begin_page(&_ring,
                                           bookId,
                                           (int32_t)(page >= 0 ? page : 0),
                                           (int32_t)(totalPages >= 0 ? totalPages : 0),
                                           ts);
    [_lock unlock];

    if (shouldFlush) {
        [self flush];
    }
}

- (void)endCurrentPage {
    [self endCurrentPageAtTimestamp:(int64_t)time(NULL)];
}

- (void)endCurrentPageAtTimestamp:(int64_t)unixTimestamp {
    int64_t ts = (unixTimestamp > 0) ? unixTimestamp : (int64_t)time(NULL);
    [_lock lock];
    k93_stat_ring_end_page(&_ring, ts);
    [_lock unlock];
}

- (BOOL)endCurrentPageAndFlush:(BOOL)forceFlush {
    return [self endCurrentPageAtTimestamp:(int64_t)time(NULL) flush:forceFlush];
}

- (BOOL)endCurrentPageAtTimestamp:(int64_t)unixTimestamp flush:(BOOL)forceFlush {
    int64_t ts = (unixTimestamp > 0) ? unixTimestamp : (int64_t)time(NULL);
    BOOL shouldFlush = forceFlush;

    [_lock lock];
    k93_stat_ring_end_page(&_ring, ts);
    if (!shouldFlush && _ring.count >= K93_STATS_FLUSH_THRESHOLD) {
        shouldFlush = YES;
    }
    [_lock unlock];

    if (shouldFlush) {
        return [self flush];
    }
    return YES;
}

- (BOOL)flush {
    K93PageStatEntry batch[K93_STATS_RING_CAPACITY];
    size_t count = 0;

    [_lock lock];
    if (_ring.count > 0) {
        count = _ring.count;
        if (count > K93_STATS_RING_CAPACITY) {
            count = K93_STATS_RING_CAPACITY;
        }
        memcpy(batch, _ring.entries, count * sizeof(K93PageStatEntry));
        _ring.count = 0;
    }
    [_lock unlock];

    if (count == 0) {
        return YES;
    }

    K93Database *db = _database;
    if (db == nil) {
        return NO;
    }

    BOOL ok = [db insertPageStatEntries:batch count:(NSUInteger)count];
    if (!ok) {
        /* Restore unflushed batch if space remains in ring buffer. */
        [_lock lock];
        for (size_t i = 0; i < count; i++) {
            (void)k93_stat_ring_record_entry(&_ring,
                                             batch[i].book_id,
                                             batch[i].page,
                                             batch[i].start_ts,
                                             batch[i].duration_s,
                                             batch[i].total_pages);
        }
        [_lock unlock];
    }
    return ok;
}

- (BOOL)handleBackgroundOrMemoryCleanup {
    return [self endCurrentPageAndFlush:YES];
}

@end
