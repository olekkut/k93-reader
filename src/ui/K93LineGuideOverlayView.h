#import <UIKit/UIKit.h>
#import "K93Theme.h"

@class K93ThemedMenuController;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93LineGuideLevelDidChangeNotification;

typedef NS_ENUM(NSInteger, K93LineGuideLevel) {
    K93LineGuideLevelOff    = 0, /* None (0% mask, hidden) */
    K93LineGuideLevelLow    = 1, /* Low (22% mask) */
    K93LineGuideLevelMedium = 2, /* Medium (48% mask) */
    K93LineGuideLevelHigh   = 3  /* High (72% mask) */
};

/*
 * Zero-RAM Line Guide Focus Dimmer (Blueprint Section 4.4).
 * Two non-interactive UIView masks (topDimView, bottomDimView, userInteractionEnabled = NO)
 * above & below an unobstructed horizontal slit (round(1.35 * lineHeight), default 36 px)
 * using theme-tuned lineGuideMaskRGB across 4 stops (Off 0%, Low 22%, Medium 48%, High 72%).
 * 44x44 right-margin drag handle; right-margin tap steps by 1 line; zero gesture conflict
 * with CoreText text selection inside the open slit.
 */
@interface K93LineGuideOverlayView : UIView

@property (nonatomic, assign) K93LineGuideLevel level;
@property (nonatomic, assign) CGFloat slitCenterY;
@property (nonatomic, assign) CGFloat lineHeight;  /* default 27.0 -> slitHeight 36.0 */
@property (nonatomic, assign) CGFloat stepHeight;  /* default 27.0 (28.0 on PDF/DjVu) */
@property (nonatomic, assign, readonly) CGFloat slitHeight;
@property (nonatomic, assign, readonly) CGRect slitRect;

@property (nonatomic, strong, readonly) UIView *topDimView;
@property (nonatomic, strong, readonly) UIView *bottomDimView;
@property (nonatomic, strong, readonly) UIView *dragHandleView;

@property (nonatomic, copy, nullable) void (^onSlitMoved)(CGFloat centerY);

+ (CGFloat)alphaForLevel:(K93LineGuideLevel)level;
+ (NSString *)displayNameForLevel:(K93LineGuideLevel)level;
+ (NSString *)shortDisplayNameForLevel:(K93LineGuideLevel)level;
+ (K93LineGuideLevel)normalizeLevel:(NSInteger)rawLevel;

/* Global persisted Line Guide level (NSUserDefaults). */
+ (K93LineGuideLevel)savedLineGuideLevel;
+ (void)setSavedLineGuideLevel:(K93LineGuideLevel)level;

/* Convenience 4-option mini-menu matching Sheet 06 (High / Medium / Low / Off). */
+ (K93ThemedMenuController *)presentLevelMenuFrom:(UIViewController *)presenter
                                     currentLevel:(K93LineGuideLevel)currentLevel
                                       sourceView:(nullable UIView *)sourceView
                                       sourceRect:(CGRect)sourceRect
                                            theme:(nullable K93Theme *)theme
                                         onSelect:(void (^)(K93LineGuideLevel level))onSelect;

- (void)applyTheme:(K93Theme *)theme;
- (void)setLineHeight:(CGFloat)lineHeight stepHeight:(CGFloat)stepHeight;
- (void)stepByLines:(NSInteger)lineDelta;

@end

NS_ASSUME_NONNULL_END
