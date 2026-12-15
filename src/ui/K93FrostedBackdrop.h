#import <UIKit/UIKit.h>
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * K93FrostedBackdrop
 * One-shot stationary 1/4-resolution NEON vImageBoxConvolve_ARGB8888 frosted backdrop.
 *
 * Captures hostView at 1/4 resolution (256x192 Landscape / 192x256 Portrait = 192.0 KB)
 * using native little-endian premultiplied BGRA (16-byte NEON aligned), runs 3-pass
 * 9x9 box convolve with kvImageGetTempBufferSize, and composites an optional subtle
 * theme tint veil.
 *
 * Lifecycle rules:
 *   - NEVER invoke inside scrollViewDidScroll:, layoutSubviews, or animations.
 *   - Automatically returns nil when UIAccessibilityIsReduceTransparencyEnabled()
 *     is enabled or when theme.isEInk is YES.
 *   - Caller MUST clear imageView.image = nil on modal dismiss and on rotation
 *     (viewWillTransitionToSize:withTransitionCoordinator:).
 */
@interface K93FrostedBackdrop : NSObject

+ (nullable UIImage *)captureFrostedBackdropFromView:(nullable UIView *)hostView
                                           tintColor:(nullable UIColor *)tintColor;

+ (nullable UIImage *)captureFrostedBackdropFromView:(nullable UIView *)hostView
                                               theme:(nullable K93Theme *)theme;

+ (BOOL)isBypassedForTheme:(nullable K93Theme *)theme;

+ (NSUInteger)estimatedBytesForImage:(nullable UIImage *)image;

@end

NS_ASSUME_NONNULL_END
