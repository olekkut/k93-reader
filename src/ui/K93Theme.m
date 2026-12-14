#import "K93Theme.h"

NSString * const K93ThemeDidChangeNotification = @"K93ThemeDidChangeNotification";
static NSString * const kK93GlobalThemeDefaultsKey = @"K93GlobalThemeMode";

static UIColor *k93_rgb(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

@interface K93Theme ()
@property (nonatomic, assign, readwrite) K93ThemeMode mode;
@property (nonatomic, copy, readwrite) NSString *displayName;
@property (nonatomic, strong, readwrite) UIColor *backgroundColor;
@property (nonatomic, strong, readwrite) UIColor *surfaceColor;
@property (nonatomic, strong, readwrite) UIColor *textColor;
@property (nonatomic, strong, readwrite) UIColor *secondaryTextColor;
@property (nonatomic, strong, readwrite) UIColor *accentColor;
@property (nonatomic, strong, readwrite) UIColor *borderColor;
@property (nonatomic, strong, readwrite) UIColor *chromeBackgroundColor;
@property (nonatomic, strong, readwrite) UIColor *codeBackgroundColor;
@property (nonatomic, strong, readwrite) UIColor *highlightColor;

@property (nonatomic, strong, readwrite) UIColor *libraryBackgroundColor;
@property (nonatomic, strong, readwrite) UIColor *libraryCardColor;
@property (nonatomic, strong, readwrite) UIColor *libraryChipBackgroundColor;
@property (nonatomic, strong, readwrite) UIColor *libraryChipSelectedColor;
@property (nonatomic, strong, readwrite) UIColor *libraryChipSelectedTextColor;
@property (nonatomic, strong, readwrite) UIColor *progressTrackColor;
@property (nonatomic, assign, readwrite) UIBlurEffectStyle blurEffectStyle;

@property (nonatomic, assign, readwrite) UIStatusBarStyle statusBarStyle;
@property (nonatomic, assign, readwrite) BOOL isDark;
@end

@implementation K93Theme

+ (instancetype)themeForMode:(K93ThemeMode)mode {
    static NSArray<K93Theme *> *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        /* 0: Day Paper (Apple Books warm ivory) */
        K93Theme *day = [[K93Theme alloc] init];
        day.mode = K93ThemeModeDay;
        day.displayName = @"Day";
        day.backgroundColor = k93_rgb(252, 251, 248, 1.0);
        day.surfaceColor = k93_rgb(255, 255, 255, 1.0);
        day.textColor = k93_rgb(29, 29, 31, 1.0);
        day.secondaryTextColor = k93_rgb(110, 110, 115, 1.0);
        day.accentColor = k93_rgb(26, 102, 214, 1.0);
        day.borderColor = k93_rgb(222, 219, 212, 1.0);
        day.chromeBackgroundColor = k93_rgb(248, 246, 242, 0.94);
        day.codeBackgroundColor = k93_rgb(240, 238, 232, 1.0);
        day.highlightColor = k93_rgb(255, 228, 122, 0.55);
        day.libraryBackgroundColor = k93_rgb(247, 245, 240, 1.0);      /* #F7F5F0 */
        day.libraryCardColor = k93_rgb(255, 255, 255, 1.0);
        day.libraryChipBackgroundColor = k93_rgb(235, 232, 224, 1.0);
        day.libraryChipSelectedColor = k93_rgb(29, 29, 31, 1.0);
        day.libraryChipSelectedTextColor = k93_rgb(255, 255, 255, 1.0);
        day.progressTrackColor = k93_rgb(228, 224, 216, 1.0);
        day.blurEffectStyle = UIBlurEffectStyleLight;
        day.statusBarStyle = UIStatusBarStyleDefault;
        day.isDark = NO;

        /* 1: Warm Sepia */
        K93Theme *sepia = [[K93Theme alloc] init];
        sepia.mode = K93ThemeModeSepia;
        sepia.displayName = @"Sepia";
        sepia.backgroundColor = k93_rgb(245, 236, 216, 1.0);
        sepia.surfaceColor = k93_rgb(251, 244, 228, 1.0);
        sepia.textColor = k93_rgb(64, 45, 28, 1.0);
        sepia.secondaryTextColor = k93_rgb(130, 104, 76, 1.0);
        sepia.accentColor = k93_rgb(164, 88, 34, 1.0);
        sepia.borderColor = k93_rgb(218, 202, 176, 1.0);
        sepia.chromeBackgroundColor = k93_rgb(240, 228, 204, 0.94);
        sepia.codeBackgroundColor = k93_rgb(233, 220, 194, 1.0);
        sepia.highlightColor = k93_rgb(242, 201, 102, 0.55);
        sepia.libraryBackgroundColor = k93_rgb(243, 235, 217, 1.0);
        sepia.libraryCardColor = k93_rgb(251, 245, 231, 1.0);
        sepia.libraryChipBackgroundColor = k93_rgb(232, 219, 195, 1.0);
        sepia.libraryChipSelectedColor = k93_rgb(138, 74, 28, 1.0);
        sepia.libraryChipSelectedTextColor = k93_rgb(255, 250, 242, 1.0);
        sepia.progressTrackColor = k93_rgb(220, 205, 180, 1.0);
        sepia.blurEffectStyle = UIBlurEffectStyleLight;
        sepia.statusBarStyle = UIStatusBarStyleDefault;
        sepia.isDark = NO;

        /* 2: E-Ink High Contrast */
        K93Theme *eink = [[K93Theme alloc] init];
        eink.mode = K93ThemeModeEInk;
        eink.displayName = @"E-Ink";
        eink.backgroundColor = k93_rgb(255, 255, 255, 1.0);
        eink.surfaceColor = k93_rgb(255, 255, 255, 1.0);
        eink.textColor = k93_rgb(0, 0, 0, 1.0);
        eink.secondaryTextColor = k93_rgb(72, 72, 72, 1.0);
        eink.accentColor = k93_rgb(0, 0, 0, 1.0);
        eink.borderColor = k93_rgb(176, 176, 176, 1.0);
        eink.chromeBackgroundColor = k93_rgb(255, 255, 255, 0.98);
        eink.codeBackgroundColor = k93_rgb(242, 242, 242, 1.0);
        eink.highlightColor = k93_rgb(208, 208, 208, 0.65);
        eink.libraryBackgroundColor = k93_rgb(255, 255, 255, 1.0);
        eink.libraryCardColor = k93_rgb(255, 255, 255, 1.0);
        eink.libraryChipBackgroundColor = k93_rgb(238, 238, 238, 1.0);
        eink.libraryChipSelectedColor = k93_rgb(0, 0, 0, 1.0);
        eink.libraryChipSelectedTextColor = k93_rgb(255, 255, 255, 1.0);
        eink.progressTrackColor = k93_rgb(218, 218, 218, 1.0);
        eink.blurEffectStyle = UIBlurEffectStyleLight;
        eink.statusBarStyle = UIStatusBarStyleDefault;
        eink.isDark = NO;

        /* 3: Night Slate Dark */
        K93Theme *night = [[K93Theme alloc] init];
        night.mode = K93ThemeModeNight;
        night.displayName = @"Night";
        night.backgroundColor = k93_rgb(18, 20, 24, 1.0);
        night.surfaceColor = k93_rgb(28, 31, 37, 1.0);
        night.textColor = k93_rgb(220, 218, 212, 1.0);
        night.secondaryTextColor = k93_rgb(144, 149, 160, 1.0);
        night.accentColor = k93_rgb(102, 162, 255, 1.0);
        night.borderColor = k93_rgb(52, 56, 66, 1.0);
        night.chromeBackgroundColor = k93_rgb(22, 24, 29, 0.94);
        night.codeBackgroundColor = k93_rgb(34, 38, 46, 1.0);
        night.highlightColor = k93_rgb(184, 148, 46, 0.45);
        night.libraryBackgroundColor = k93_rgb(20, 22, 26, 1.0);       /* #14161A */
        night.libraryCardColor = k93_rgb(30, 33, 40, 1.0);
        night.libraryChipBackgroundColor = k93_rgb(40, 44, 54, 1.0);
        night.libraryChipSelectedColor = k93_rgb(102, 162, 255, 1.0);
        night.libraryChipSelectedTextColor = k93_rgb(14, 16, 20, 1.0);
        night.progressTrackColor = k93_rgb(46, 50, 60, 1.0);
        night.blurEffectStyle = UIBlurEffectStyleDark;
        night.statusBarStyle = UIStatusBarStyleLightContent;
        night.isDark = YES;

        cached = @[day, sepia, eink, night];
    });

    NSInteger idx = (NSInteger)mode;
    if (idx < 0 || idx >= (NSInteger)cached.count) {
        idx = 0;
    }
    return cached[(NSUInteger)idx];
}

+ (NSArray<K93Theme *> *)allThemes {
    return @[
        [self themeForMode:K93ThemeModeDay],
        [self themeForMode:K93ThemeModeSepia],
        [self themeForMode:K93ThemeModeEInk],
        [self themeForMode:K93ThemeModeNight]
    ];
}

+ (K93ThemeMode)savedGlobalThemeMode {
    NSInteger raw = [[NSUserDefaults standardUserDefaults] integerForKey:kK93GlobalThemeDefaultsKey];
    if (raw < K93ThemeModeDay || raw > K93ThemeModeNight) {
        return K93ThemeModeDay;
    }
    return (K93ThemeMode)raw;
}

+ (void)setSavedGlobalThemeMode:(K93ThemeMode)mode {
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)mode forKey:kK93GlobalThemeDefaultsKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:K93ThemeDidChangeNotification object:nil];
}

+ (instancetype)currentGlobalTheme {
    return [self themeForMode:[self savedGlobalThemeMode]];
}

- (void)applyToTextLayoutConfig:(K93TextLayoutConfig *)config {
    if (!config) return;
    config.themeMode = self.mode;
    config.textColor = self.textColor;
    config.backgroundColor = self.backgroundColor;
    config.accentColor = self.accentColor;
    config.codeBackgroundColor = self.codeBackgroundColor;
    config.mutedTextColor = self.secondaryTextColor;
}

@end
