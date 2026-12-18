#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93CoreTextPaginator.h"
#import "K93ThemeTokens.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93ThemeDidChangeNotification;
FOUNDATION_EXPORT NSString * const K93ThemeModeUserDefaultsKey;

@interface K93Theme : NSObject

@property (nonatomic, assign, readonly) K93ThemeMode mode;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSString *shortDisplayName;
@property (nonatomic, assign, readonly) K93ThemeTokenSpec tokenSpec;

/* Calibrated WCAG 2.1 IPS LCD semantic palette */
@property (nonatomic, strong, readonly) UIColor *canvasColor;
@property (nonatomic, strong, readonly) UIColor *elevatedColor;
@property (nonatomic, strong, readonly) UIColor *elevatedSurface95Color;
@property (nonatomic, strong, readonly) UIColor *hairlineColor;
@property (nonatomic, strong, readonly) UIColor *inkColor;
@property (nonatomic, strong, readonly) UIColor *mutedColor;
@property (nonatomic, strong, readonly) UIColor *accentColor;
@property (nonatomic, copy, readonly) NSArray<UIColor *> *highlightColors;
@property (nonatomic, copy, readonly) NSArray<NSString *> *highlightColorHexes;

/* v0.9.0 WCAG 2.1 AA/AAA Specular Glass & Overlay tokens */
@property (nonatomic, strong, readonly) UIColor *capsuleFillColor;
@property (nonatomic, strong, readonly) UIColor *sheetFillColor;
@property (nonatomic, strong, readonly) UIColor *reduceTransparencyFillColor;
@property (nonatomic, strong, readonly) UIColor *specularTopColor;
@property (nonatomic, strong, readonly) UIColor *specularBottomColor;
@property (nonatomic, strong, readonly) UIColor *outerBorderColor;
@property (nonatomic, strong, readonly) UIColor *primaryOnGlassColor;
@property (nonatomic, strong, readonly) UIColor *secondaryOnGlassColor;
@property (nonatomic, strong, readonly) UIColor *accentOnGlassColor;
@property (nonatomic, strong, readonly) UIColor *onAccentButtonColor;
@property (nonatomic, strong, readonly) UIColor *destructiveOnGlassColor;
@property (nonatomic, strong, readonly) UIColor *activePillFillColor;
@property (nonatomic, strong, readonly) UIColor *frostedBackdropTintColor;
@property (nonatomic, assign, readonly) K93RGB8 lineGuideMaskRGB;

/* Universal K93ApplianceKit v2.0.0 semantic tokens */
@property (nonatomic, strong, readonly) UIColor *successColor;
@property (nonatomic, strong, readonly) UIColor *warningColor;
@property (nonatomic, strong, readonly) UIColor *dangerColor;
@property (nonatomic, strong, readonly) UIColor *infoColor;
@property (nonatomic, strong, readonly) UIColor *codeTextColor;
@property (nonatomic, strong, readonly) UIColor *gridLineColor;
@property (nonatomic, strong, readonly) UIColor *chartLine1Color;
@property (nonatomic, strong, readonly) UIColor *chartLine2Color;

/* Backwards-compatible & K93ApplianceKit-compatible aliases backed by the calibrated palette */
@property (nonatomic, strong, readonly) UIColor *backgroundColor;
@property (nonatomic, strong, readonly) UIColor *surfaceColor;
@property (nonatomic, strong, readonly) UIColor *cardColor;
@property (nonatomic, strong, readonly) UIColor *textColor;
@property (nonatomic, strong, readonly) UIColor *secondaryTextColor;
@property (nonatomic, strong, readonly) UIColor *borderColor;
@property (nonatomic, strong, readonly) UIColor *chromeBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *codeBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *highlightColor;
@property (nonatomic, strong, readonly) UIColor *chipBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *chipSelectedColor;
@property (nonatomic, strong, readonly) UIColor *chipSelectedTextColor;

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
@property (nonatomic, assign, readonly) BOOL isEInk;
@property (nonatomic, assign, readonly) BOOL prefersOpaqueChrome;

+ (instancetype)themeForMode:(K93ThemeMode)mode;
+ (NSArray<K93Theme *> *)allThemes;
+ (K93ThemeMode)savedThemeMode;
+ (void)setSavedThemeMode:(K93ThemeMode)mode;
+ (instancetype)currentTheme;
+ (K93ThemeMode)savedGlobalThemeMode;
+ (void)setSavedGlobalThemeMode:(K93ThemeMode)mode;
+ (instancetype)currentGlobalTheme;

- (UIColor *)elevatedColorWithAlpha:(CGFloat)alpha;
- (UIColor *)lineGuideMaskColorWithAlpha:(CGFloat)alpha;
- (void)applyToTextLayoutConfig:(K93TextLayoutConfig *)config;

@end

NS_ASSUME_NONNULL_END
