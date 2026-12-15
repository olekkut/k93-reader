#import <UIKit/UIKit.h>
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * K93GlassAssetFactory
 * Pre-baked 1x (132 PPI) 9-slice specular glass texture factory for iPad 2 (SGX543MP2).
 *
 * Bakes 5 minimal templates per active theme (totaling 32,320 B / 31.56 KB at scale=1.0f):
 *   - 48x44 capsule pill     (r=22) -> 8,448 B
 *   - 44x44 circle button    (r=22) -> 7,744 B
 *   - 40x36 active tab pill  (r=18) -> 5,760 B
 *   - 36x36 sheet card       (r=18) -> 5,184 B
 *   - 36x36 popover card     (r=16) -> 5,184 B
 *
 * All templates return UIImageResizingModeStretch resizable images with >= 2 px stretchable
 * center bands. Automatically switches to opaque reduceTransparencyFillColor when
 * UIAccessibilityIsReduceTransparencyEnabled() is active or in E-Ink mode.
 *
 * Only the active theme's 5 templates are retained in cache at once (<= 32,320 B);
 * switching themes, toggling Reduce Transparency, or receiving a memory warning clears
 * the prior cache immediately.
 */
@interface K93GlassAssetFactory : NSObject

+ (UIImage *)capsulePillImageForTheme:(K93Theme *)theme;
+ (UIImage *)circleButtonImageForTheme:(K93Theme *)theme;
+ (UIImage *)activeTabPillImageForTheme:(K93Theme *)theme;
+ (UIImage *)sheetCardImageForTheme:(K93Theme *)theme;
+ (UIImage *)popoverCardImageForTheme:(K93Theme *)theme;

/* Low-level 9-slice baker matching Blueprint Section 4.1 (strict scale=1.0f, x+0.5f snapping). */
+ (UIImage *)bakedGlassImageWithTheme:(K93Theme *)theme
                                 size:(CGSize)size
                         cornerRadius:(CGFloat)radius
                              isSheet:(BOOL)isSheet;

/* Explicit forceOpaque variant for deterministic Reduce Transparency testing. */
+ (UIImage *)bakedGlassImageWithTheme:(K93Theme *)theme
                                 size:(CGSize)size
                         cornerRadius:(CGFloat)radius
                              isSheet:(BOOL)isSheet
                          forceOpaque:(BOOL)forceOpaque;

/* Pre-bakes all 5 templates for the given theme (replacing any previously cached theme). */
+ (void)prebakeAssetsForTheme:(K93Theme *)theme;

/* Immediately clears all cached 9-slice templates. */
+ (void)clearCache;

/* Total RGBA pixel bytes currently retained in the template cache (0 or 32,320 B). */
+ (NSUInteger)totalCachedBytes;

/* YES when opaque fallback is active (Reduce Transparency enabled or theme.isEInk). */
+ (BOOL)isUsingOpaqueFallbackForTheme:(K93Theme *)theme;

@end

NS_ASSUME_NONNULL_END
