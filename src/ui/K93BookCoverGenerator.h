#import <UIKit/UIKit.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * Generates crisp, lightweight 2:3 typographic clothbound book-spine covers for
 * books without embedded cover art. Color-keyed by format with subtle deterministic
 * tonal variation, a deterministic 16-item LRU cache (<= 2.8 MB), and automatic
 * memory-warning eviction (avoiding the iOS 8 NSCache post-memory-warning bug).
 */
@interface K93BookCoverGenerator : NSObject

+ (instancetype)sharedGenerator;

/* Cohesive editorial color for format pills, badges, and cover accents. */
+ (UIColor *)badgeColorForFormat:(K93BookFormat)format;

/* Returns cached or freshly rendered typographic cover (thread-safe). */
- (UIImage *)coverImageForBook:(K93Book *)book size:(CGSize)size;

/* Synchronous cache lookup only (nil if not yet rendered). */
- (nullable UIImage *)cachedCoverImageForBook:(K93Book *)book size:(CGSize)size;

/* Evicts all cached sizes for a specific book from the in-memory LRU. */
- (void)evictCoverForBook:(K93Book *)book;

/* Clears in-memory generated cover cache. */
- (void)clearCache;

/* Deterministic LRU diagnostics (v0.5.0). */
@property (nonatomic, assign, readonly) NSUInteger cachedItemCount;
@property (nonatomic, assign, readonly) NSUInteger cachedByteCount;
@property (nonatomic, assign, readonly) NSUInteger maxCacheItems;
@property (nonatomic, assign, readonly) NSUInteger maxCacheBytes;

@end

NS_ASSUME_NONNULL_END
