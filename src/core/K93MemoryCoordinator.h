#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93MemoryTier) {
    K93MemoryTierNone = 0,
    K93MemoryTier1    = 1, /* Entering Reader / Background: Bookshelf cover LRU, NSURLCache, sqlite3_release_memory */
    K93MemoryTier2    = 2, /* First didReceiveMemoryWarning: PDF/DjVu page+/-1 cache, ScanEnhancer scratch, active_book_fts */
    K93MemoryTier3    = 3  /* Repeated/Critical warning: unregister non-active custom fonts, CTFontRef cache, safe tiled zoom reset */
};

/*
 * Posted synchronously on every handleMemoryTier: invocation.
 * userInfo[K93MemoryCoordinatorTierKey] contains @(K93MemoryTier).
 */
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorDidTriggerTierNotification;
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorTierKey;

/*
 * Targeted subsystem notifications posted during Tier 2 / Tier 3 dispatch:
 * - EvictPageCache: PDF/DjVu readers evict (page +/- 1) cache; K93ScanEnhancer calls releaseScratchBuffers.
 * - ResetTiledZoom: Active tiled PDF/DjVu views reset zoom scale safely (NEVER tiledLayer.contents = nil).
 */
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorEvictPageCacheNotification;
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorResetTiledZoomNotification;

typedef void (^K93MemoryTierHandlerBlock)(K93MemoryTier tier);

@interface K93MemoryCoordinator : NSObject

@property (nonatomic, assign, readonly, getter=isObserving) BOOL observing;
@property (nonatomic, assign, readonly) K93MemoryTier lastTriggeredTier;
@property (nonatomic, assign, readonly) NSUInteger warningCountInWindow;
@property (nonatomic, assign, readonly) NSUInteger totalDispatchCount;

+ (instancetype)sharedCoordinator;

/* Installs UIApplication lifecycle and memory warning observers (idempotent). */
- (void)startObserving;
- (void)stopObserving;

/* Lifecycle entry points. */
- (void)notifyDidEnterReader;
- (void)notifyDidEnterBackground;
- (void)handleDidReceiveMemoryWarning;
- (void)resetWarningEscalation;

/*
 * Synchronously executes the specified memory pressure tier (cascading lower-tier cleanup
 * as appropriate) and notifies all observers and registered handlers.
 * Safe to invoke directly from K93SelfTest.m for Tier 1, Tier 2, and Tier 3 checks.
 */
- (void)handleMemoryTier:(K93MemoryTier)tier;

/* Optional keyed handler registration for subsystems (e.g. K93ScanEnhancer, active readers). */
- (void)registerHandler:(K93MemoryTierHandlerBlock)handler
             forMinTier:(K93MemoryTier)minTier
                    key:(NSString *)key;
- (void)unregisterHandlerForKey:(NSString *)key;

@end

NS_ASSUME_NONNULL_END
