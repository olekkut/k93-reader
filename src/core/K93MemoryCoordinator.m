#import "K93MemoryCoordinator.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93ReadingStatsTracker.h"
#import "K93FontManager.h"
#import "K93ScanEnhancer.h"
#import "K93GlassAssetFactory.h"
#import "net/K93NetClient.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <sys/resource.h>
#import <sqlite3.h>
#import <limits.h>

NSString * const K93MemoryCoordinatorDidTriggerTierNotification  = @"K93MemoryCoordinatorDidTriggerTierNotification";
NSString * const K93MemoryCoordinatorTierKey                     = @"tier";
NSString * const K93MemoryCoordinatorRSSBytesKey                 = @"rssBytes";
NSString * const K93MemoryCoordinatorDidExceedBudgetNotification = @"K93MemoryCoordinatorDidExceedBudgetNotification";
NSString * const K93MemoryCoordinatorTrimCoversOnlyKey           = @"trimCoversOnly";
NSString * const K93MemoryCoordinatorCoverBudgetBytesKey         = @"coverBudgetBytes";
NSString * const K93MemoryCoordinatorEvictPageCacheNotification  = @"K93MemoryCoordinatorEvictPageCacheNotification";
NSString * const K93MemoryCoordinatorResetTiledZoomNotification  = @"K93MemoryCoordinatorResetTiledZoomNotification";

static const double kK93MemoryEscalationWindowSec = 30.0;
static const NSUInteger kK93ReaderCoverTrimBudgetBytes = 1024u * 1024u; /* 1 MB */
static const uint64_t kK93DefaultRSSBudgetBytes = 30ULL * 1024ULL * 1024ULL; /* 30 MB */

@interface K93LibraryManager (K93MemoryCoordinatorCoverTrim)
- (void)trimMemoryCacheToBytes:(NSUInteger)maxBytes;
@end

@interface K93MemoryTierHandlerEntry : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, assign) K93MemoryTier minTier;
@property (nonatomic, copy) K93MemoryTierHandlerBlock handler;
@end

@implementation K93MemoryTierHandlerEntry
@end

@interface K93MemoryCoordinator () {
    NSLock *_lock;
    BOOL _observing;
    K93MemoryTier _lastTriggeredTier;
    NSUInteger _warningCountInWindow;
    NSUInteger _totalDispatchCount;
    double _lastWarningTime;
    uint64_t _peakRSSBytes;
    uint64_t _rssBudgetBytes;
    NSMutableDictionary<NSString *, K93MemoryTierHandlerEntry *> *_handlers;
}
@end

@implementation K93MemoryCoordinator

+ (instancetype)sharedCoordinator {
    static K93MemoryCoordinator *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93MemoryCoordinator alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = [[NSLock alloc] init];
        _observing = NO;
        _lastTriggeredTier = K93MemoryTierNone;
        _warningCountInWindow = 0;
        _totalDispatchCount = 0;
        _lastWarningTime = 0.0;
        _peakRSSBytes = 0;
        _rssBudgetBytes = kK93DefaultRSSBudgetBytes;
        _handlers = [NSMutableDictionary dictionary];

        /* Zero shared NSURLCache RAM & disk buffers on init to prevent silent RSS creep. */
        NSURLCache *sharedCache = [NSURLCache sharedURLCache];
        sharedCache.memoryCapacity = 0;
        sharedCache.diskCapacity = 0;
        [sharedCache removeAllCachedResponses];
    }
    return self;
}

- (void)dealloc {
    [self stopObserving];
}

- (BOOL)isObserving {
    [_lock lock];
    BOOL obs = _observing;
    [_lock unlock];
    return obs;
}

- (K93MemoryTier)lastTriggeredTier {
    [_lock lock];
    K93MemoryTier tier = _lastTriggeredTier;
    [_lock unlock];
    return tier;
}

- (NSUInteger)warningCountInWindow {
    [_lock lock];
    NSUInteger count = _warningCountInWindow;
    [_lock unlock];
    return count;
}

- (NSUInteger)totalDispatchCount {
    [_lock lock];
    NSUInteger count = _totalDispatchCount;
    [_lock unlock];
    return count;
}

- (uint64_t)rssBudgetBytes {
    [_lock lock];
    uint64_t b = _rssBudgetBytes;
    [_lock unlock];
    return b;
}

- (void)setRssBudgetBytes:(uint64_t)rssBudgetBytes {
    [_lock lock];
    _rssBudgetBytes = rssBudgetBytes;
    [_lock unlock];
}

- (uint64_t)currentRSSBytes {
    uint64_t cur = 0;
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        cur = (uint64_t)info.resident_size;
    }
    [_lock lock];
    if (cur > _peakRSSBytes) {
        _peakRSSBytes = cur;
    }
    [_lock unlock];
    return cur;
}

- (uint64_t)peakRSSBytes {
    uint64_t cur = [self currentRSSBytes];
    uint64_t peak = cur;
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        if ((uint64_t)info.resident_size_max > peak) {
            peak = (uint64_t)info.resident_size_max;
        }
    }
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
        if ((uint64_t)ru.ru_maxrss > peak) {
            peak = (uint64_t)ru.ru_maxrss;
        }
    }
    [_lock lock];
    if (_peakRSSBytes > peak) {
        peak = _peakRSSBytes;
    } else {
        _peakRSSBytes = peak;
    }
    [_lock unlock];
    return peak;
}

- (void)resetPeakRSS {
    uint64_t cur = [self currentRSSBytes];
    [_lock lock];
    _peakRSSBytes = cur;
    [_lock unlock];
}

- (void)startObserving {
    [_lock lock];
    if (_observing) {
        [_lock unlock];
        return;
    }
    _observing = YES;
    [_lock unlock];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(onMemoryWarningNotification:)
               name:UIApplicationDidReceiveMemoryWarningNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(onDidEnterBackgroundNotification:)
               name:UIApplicationDidEnterBackgroundNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(onWillEnterForegroundNotification:)
               name:UIApplicationWillEnterForegroundNotification
             object:nil];
}

- (void)stopObserving {
    [_lock lock];
    if (!_observing) {
        [_lock unlock];
        return;
    }
    _observing = NO;
    [_lock unlock];

    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)onMemoryWarningNotification:(NSNotification *)note {
    (void)note;
    [self handleDidReceiveMemoryWarning];
}

- (void)onDidEnterBackgroundNotification:(NSNotification *)note {
    (void)note;
    [self notifyDidEnterBackground];
}

- (void)onWillEnterForegroundNotification:(NSNotification *)note {
    (void)note;
    [self resetWarningEscalation];
}

- (void)notifyDidEnterReader {
    /* Heavy document reader (PDF/DjVu/EPUB/CBZ): trim cover cache to 1 MB instead of full clear. */
    [self handleMemoryTier:K93MemoryTier1 trimCoversOnly:YES];
}

- (void)notifyDidPresentLightweightModal {
    /*
     * Lightweight modal sheets over the visible Library (e.g. Audiobook Player, Book Details):
     * flush pending reading stats & freeable SQLite scratch, but DO NOT flush or trim
     * K93LibraryManager.coverCache so visible Library covers never blank-blink!
     */
    [K93ReadingStatsTracker flushSharedTrackerIfInitialized];
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    (void)sqlite3_release_memory(INT_MAX);
}

- (void)notifyDidEnterBackground {
    [self handleMemoryTier:K93MemoryTier1 trimCoversOnly:NO];
}

- (void)resetWarningEscalation {
    [_lock lock];
    _warningCountInWindow = 0;
    _lastWarningTime = 0.0;
    [_lock unlock];
}

- (void)handleDidReceiveMemoryWarning {
    double now = CACurrentMediaTime();
    K93MemoryTier targetTier = K93MemoryTier2;

    [_lock lock];
    if (_lastWarningTime > 0.0 && (now - _lastWarningTime) <= kK93MemoryEscalationWindowSec) {
        _warningCountInWindow++;
    } else {
        _warningCountInWindow = 1;
    }
    _lastWarningTime = now;
    if (_warningCountInWindow >= 2) {
        targetTier = K93MemoryTier3;
    }
    [_lock unlock];

    [self handleMemoryTier:targetTier trimCoversOnly:NO];
}

- (void)registerHandler:(K93MemoryTierHandlerBlock)handler
             forMinTier:(K93MemoryTier)minTier
                    key:(NSString *)key {
    if (!handler || key.length == 0) {
        return;
    }
    K93MemoryTierHandlerEntry *entry = [[K93MemoryTierHandlerEntry alloc] init];
    entry.key = key;
    entry.minTier = minTier;
    entry.handler = handler;

    [_lock lock];
    _handlers[key] = entry;
    [_lock unlock];
}

- (void)unregisterHandlerForKey:(NSString *)key {
    if (key.length == 0) {
        return;
    }
    [_lock lock];
    [_handlers removeObjectForKey:key];
    [_lock unlock];
}

- (void)handleMemoryTier:(K93MemoryTier)tier {
    [self handleMemoryTier:tier trimCoversOnly:NO];
}

- (void)handleMemoryTier:(K93MemoryTier)tier trimCoversOnly:(BOOL)trimCoversOnly {
    if (tier < K93MemoryTier1 || tier > K93MemoryTier3) {
        return;
    }

    /* Full clear is always enforced on Tier 2 / Tier 3. */
    BOOL useTrimOnly = (trimCoversOnly && tier == K93MemoryTier1);

    NSArray<K93MemoryTierHandlerEntry *> *matchingHandlers = nil;
    [_lock lock];
    _lastTriggeredTier = tier;
    _totalDispatchCount++;
    if (_handlers.count > 0) {
        NSMutableArray<K93MemoryTierHandlerEntry *> *list = [NSMutableArray arrayWithCapacity:_handlers.count];
        for (K93MemoryTierHandlerEntry *entry in _handlers.allValues) {
            if (entry.minTier <= tier) {
                [list addObject:entry];
            }
        }
        matchingHandlers = list;
    }
    [_lock unlock];

    /* Tier 1: Flush pending reading stats, trim or clear cover LRU, clear NSURLCache, release SQLite memory. */
    [K93ReadingStatsTracker flushSharedTrackerIfInitialized];
    K93LibraryManager *libMgr = [K93LibraryManager sharedManager];
    if (useTrimOnly) {
        if ([libMgr respondsToSelector:@selector(trimMemoryCacheToBytes:)]) {
            [libMgr trimMemoryCacheToBytes:kK93ReaderCoverTrimBudgetBytes];
        }
    } else {
        [libMgr clearMemoryCache];
    }
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    [[K93Database sharedDatabase] releaseMemory];
    (void)sqlite3_release_memory(INT_MAX);

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];

    /* Tier 2: PDF/DjVu page+/-1 cache eviction, ScanEnhancer scratch release, active_book_fts purge, glass cache clear, Keep-Alive pool drain. */
    if (tier >= K93MemoryTier2) {
        [K93ScanEnhancer releaseScratchBuffers];
        [K93GlassAssetFactory clearCache];
        [[K93Database sharedDatabase] purgeActiveBookFTS];
        [[K93NetClient sharedClient] drainConnectionPool];
        [nc postNotificationName:K93MemoryCoordinatorEvictPageCacheNotification
                          object:self
                        userInfo:@{K93MemoryCoordinatorTierKey: @(tier)}];
    }

    /* Tier 3: Unregister non-active custom fonts, clear CTFontRef cache, clear TLS session cache, safe tiled zoom reset. */
    if (tier >= K93MemoryTier3) {
        [K93FontManager unregisterNonActiveCustomFonts];
        [K93FontManager clearFontCache];
        [[K93NetClient sharedClient] clearTLSSessionCache];
        [nc postNotificationName:K93MemoryCoordinatorResetTiledZoomNotification
                          object:self
                        userInfo:@{K93MemoryCoordinatorTierKey: @(tier)}];
    }

    for (K93MemoryTierHandlerEntry *entry in matchingHandlers) {
        if (entry.handler) {
            entry.handler(tier);
        }
    }

    uint64_t curRSS = [self currentRSSBytes];
    (void)[self peakRSSBytes];

    /* K93TelemetryRecorder observes K93MemoryCoordinatorDidTriggerTierNotification directly. */
    NSDictionary *info = @{
        K93MemoryCoordinatorTierKey: @(tier),
        K93MemoryCoordinatorRSSBytesKey: @(curRSS),
        K93MemoryCoordinatorTrimCoversOnlyKey: @(useTrimOnly),
        K93MemoryCoordinatorCoverBudgetBytesKey: @(useTrimOnly ? kK93ReaderCoverTrimBudgetBytes : 0u)
    };
    [nc postNotificationName:K93MemoryCoordinatorDidTriggerTierNotification
                      object:self
                    userInfo:info];
}

@end
