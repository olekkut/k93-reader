#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93MemoryTier) {
    K93MemoryTierNone = 0,
    K93MemoryTier1    = 1, /* Entering Reader / Background: Bookshelf cover trim/clear, NSURLCache, sqlite3_release_memory */
    K93MemoryTier2    = 2, /* First didReceiveMemoryWarning: PDF/DjVu page+/-1 cache, ScanEnhancer scratch, active_book_fts */
    K93MemoryTier3    = 3  /* Repeated/Critical warning: unregister non-active custom fonts, CTFontRef cache, safe tiled zoom reset */
};

/*
 * Posted synchronously on every handleMemoryTier: invocation.
 * userInfo[K93MemoryCoordinatorTierKey] contains @(K93MemoryTier).
 * userInfo[K93MemoryCoordinatorTrimCoversOnlyKey] contains @(YES) when entering a document
 * reader (trim cover cache to K93MemoryCoordinatorCoverBudgetBytesKey = 1 MB rather than
 * full clear), or @(NO) on background / Tier 2 / Tier 3 full clear.
 */
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorDidTriggerTierNotification;
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorTierKey;
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorRSSBytesKey;
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorDidExceedBudgetNotification;
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorTrimCoversOnlyKey;
FOUNDATION_EXPORT NSString * const K93MemoryCoordinatorCoverBudgetBytesKey;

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
@property (nonatomic, assign) uint64_t rssBudgetBytes;

+ (instancetype)sharedCoordinator;

/* Live Mach resident memory telemetry (K93ApplianceKit v2.0.0 compatible). */
- (uint64_t)currentRSSBytes;
- (uint64_t)peakRSSBytes;
- (void)resetPeakRSS;

/* Installs UIApplication lifecycle and memory warning observers (idempotent). */
- (void)startObserving;
- (void)stopObserving;

/* Lifecycle entry points. */
/* Heavy document readers (PDF/DjVu/EPUB/CBZ): trims cover cache to 1 MB instead of blanking Library. */
- (void)notifyDidEnterReader;
/* Lightweight modal sheets over visible Library (e.g. Audiobook Player): flushes stats/SQLite without touching cover cache! */
- (void)notifyDidPresentLightweightModal;
/* Background transition: full Tier 1 flush including cover cache clear. */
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
