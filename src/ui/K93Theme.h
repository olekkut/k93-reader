#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93CoreTextPaginator.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93ThemeDidChangeNotification;

@interface K93Theme : NSObject

@property (nonatomic, assign, readonly) K93ThemeMode mode;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSString *shortDisplayName;

/* Calibrated WCAG 2.1 IPS LCD semantic palette (v0.5.0) */
@property (nonatomic, strong, readonly) UIColor *canvasColor;
@property (nonatomic, strong, readonly) UIColor *elevatedColor;
@property (nonatomic, strong, readonly) UIColor *elevatedSurface95Color;
@property (nonatomic, strong, readonly) UIColor *hairlineColor;
@property (nonatomic, strong, readonly) UIColor *inkColor;
@property (nonatomic, strong, readonly) UIColor *mutedColor;
@property (nonatomic, strong, readonly) UIColor *accentColor;
@property (nonatomic, copy, readonly) NSArray<UIColor *> *highlightColors;
@property (nonatomic, copy, readonly) NSArray<NSString *> *highlightColorHexes;

/* Backwards-compatible aliases backed by the calibrated v0.5.0 palette */
@property (nonatomic, strong, readonly) UIColor *backgroundColor;
@property (nonatomic, strong, readonly) UIColor *surfaceColor;
@property (nonatomic, strong, readonly) UIColor *textColor;
@property (nonatomic, strong, readonly) UIColor *secondaryTextColor;
@property (nonatomic, strong, readonly) UIColor *borderColor;
@property (nonatomic, strong, readonly) UIColor *chromeBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *codeBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *highlightColor;

/* Library & Reading chrome surface tokens (ZERO blur / ZERO visual effect slabs) */
@property (nonatomic, strong, readonly) UIColor *libraryBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *libraryCardColor;
@property (nonatomic, strong, readonly) UIColor *libraryChipBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *libraryChipSelectedColor;
@property (nonatomic, strong, readonly) UIColor *libraryChipSelectedTextColor;
@property (nonatomic, strong, readonly) UIColor *progressTrackColor;

@property (nonatomic, assign, readonly) UIStatusBarStyle statusBarStyle;
@property (nonatomic, assign, readonly) BOOL isDark;
@property (nonatomic, assign, readonly) BOOL isLightTheme;

+ (instancetype)themeForMode:(K93ThemeMode)mode;
+ (NSArray<K93Theme *> *)allThemes;
+ (K93ThemeMode)savedGlobalThemeMode;
+ (void)setSavedGlobalThemeMode:(K93ThemeMode)mode;
+ (instancetype)currentGlobalTheme;

- (UIColor *)elevatedColorWithAlpha:(CGFloat)alpha;
- (void)applyToTextLayoutConfig:(K93TextLayoutConfig *)config;

@end

NS_ASSUME_NONNULL_END
