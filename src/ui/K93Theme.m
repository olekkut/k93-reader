#import "K93Theme.h"

NSString * const K93ThemeDidChangeNotification = @"K93ThemeDidChangeNotification";
static NSString * const kK93GlobalThemeDefaultsKey = @"K93GlobalThemeMode";

static UIColor *k93_hex(uint32_t rgb, CGFloat alpha) {
    CGFloat r = (CGFloat)((rgb >> 16) & 0xFF) / 255.0;
    CGFloat g = (CGFloat)((rgb >> 8) & 0xFF) / 255.0;
    CGFloat b = (CGFloat)(rgb & 0xFF) / 255.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:alpha];
}

@interface K93Theme ()
@property (nonatomic, assign, readwrite) K93ThemeMode mode;
@property (nonatomic, copy, readwrite) NSString *displayName;
@property (nonatomic, copy, readwrite) NSString *shortDisplayName;

@property (nonatomic, strong, readwrite) UIColor *canvasColor;
@property (nonatomic, strong, readwrite) UIColor *elevatedColor;
@property (nonatomic, strong, readwrite) UIColor *elevatedSurface95Color;
@property (nonatomic, strong, readwrite) UIColor *hairlineColor;
@property (nonatomic, strong, readwrite) UIColor *inkColor;
@property (nonatomic, strong, readwrite) UIColor *mutedColor;
@property (nonatomic, strong, readwrite) UIColor *accentColor;
@property (nonatomic, copy, readwrite) NSArray<UIColor *> *highlightColors;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *highlightColorHexes;

@property (nonatomic, strong, readwrite) UIColor *backgroundColor;
@property (nonatomic, strong, readwrite) UIColor *surfaceColor;
@property (nonatomic, strong, readwrite) UIColor *textColor;
@property (nonatomic, strong, readwrite) UIColor *secondaryTextColor;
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

@property (nonatomic, assign, readwrite) UIStatusBarStyle statusBarStyle;
@property (nonatomic, assign, readwrite) BOOL isDark;
@property (nonatomic, assign, readwrite) BOOL isLightTheme;
@end

@implementation K93Theme

static K93Theme *k93_makeTheme(K93ThemeMode mode,
                               NSString *displayName,
                               NSString *shortName,
                               uint32_t canvasHex,
                               uint32_t elevatedHex,
                               uint32_t hairlineHex,
                               uint32_t inkHex,
                               uint32_t mutedHex,
                               uint32_t accentHex,
                               uint32_t codeBgHex,
                               uint32_t chipBgHex,
                               uint32_t chipSelHex,
                               uint32_t chipSelTextHex,
                               const uint32_t hlHex[4],
                               NSArray<NSString *> *hlHexStrings,
                               BOOL isLightTheme) {
    K93Theme *t = [[K93Theme alloc] init];
    t.mode = mode;
    t.displayName = displayName;
    t.shortDisplayName = shortName;

    t.canvasColor = k93_hex(canvasHex, 1.0);
    t.elevatedColor = k93_hex(elevatedHex, 1.0);
    t.elevatedSurface95Color = k93_hex(elevatedHex, 0.95);
    t.hairlineColor = k93_hex(hairlineHex, 1.0);
    t.inkColor = k93_hex(inkHex, 1.0);
    t.mutedColor = k93_hex(mutedHex, 1.0);
    t.accentColor = k93_hex(accentHex, 1.0);

    NSArray<UIColor *> *hls = @[
        k93_hex(hlHex[0], 1.0),
        k93_hex(hlHex[1], 1.0),
        k93_hex(hlHex[2], 1.0),
        k93_hex(hlHex[3], 1.0)
    ];
    t.highlightColors = hls;
    t.highlightColorHexes = hlHexStrings;

    /* Backwards-compatible aliases */
    t.backgroundColor = t.canvasColor;
    t.surfaceColor = t.elevatedColor;
    t.textColor = t.inkColor;
    t.secondaryTextColor = t.mutedColor;
    t.borderColor = t.hairlineColor;
    t.chromeBackgroundColor = t.elevatedSurface95Color;
    t.codeBackgroundColor = k93_hex(codeBgHex, 1.0);
    t.highlightColor = hls[0];

    t.libraryBackgroundColor = t.canvasColor;
    t.libraryCardColor = t.elevatedColor;
    t.libraryChipBackgroundColor = k93_hex(chipBgHex, 1.0);
    t.libraryChipSelectedColor = k93_hex(chipSelHex, 1.0);
    t.libraryChipSelectedTextColor = k93_hex(chipSelTextHex, 1.0);
    t.progressTrackColor = t.hairlineColor;

    t.isLightTheme = isLightTheme;
    t.isDark = !isLightTheme;
    t.statusBarStyle = isLightTheme ? UIStatusBarStyleDefault : UIStatusBarStyleLightContent;
    return t;
}

+ (instancetype)themeForMode:(K93ThemeMode)mode {
    static NSArray<K93Theme *> *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        /* 0: Day Paper (Canvas #F7F5F0, Elevated #FAF8F4, Hairline #DDD9D0, Ink #1E1D1B, Muted #5E5B55, Accent #2E5A78) */
        const uint32_t dayHL[4] = { 0xF5E18C, 0xBFE3C0, 0xBDD7EE, 0xF2C4C4 };
        K93Theme *day = k93_makeTheme(
            K93ThemeModeDay, @"Day Paper", @"Day",
            0xF7F5F0, 0xFAF8F4, 0xDDD9D0, 0x1E1D1B, 0x5E5B55, 0x2E5A78,
            0xEFECE4, 0xEAE6DD, 0x2E5A78, 0xFAF8F4,
            dayHL, @[@"#F5E18C", @"#BFE3C0", @"#BDD7EE", @"#F2C4C4"],
            YES);

        /* 1: Warm Sepia (Canvas #F0E6D2, Elevated #F4ECDC, Hairline #D7C9B0, Ink #2D241C, Muted #6E5E4E, Accent #7A4B2A) */
        const uint32_t sepiaHL[4] = { 0xEAD278, 0xB9D8B4, 0xB3CCE0, 0xE5B5B2 };
        K93Theme *sepia = k93_makeTheme(
            K93ThemeModeSepia, @"Warm Sepia", @"Sepia",
            0xF0E6D2, 0xF4ECDC, 0xD7C9B0, 0x2D241C, 0x6E5E4E, 0x7A4B2A,
            0xE6DAC2, 0xE4D7BE, 0x7A4B2A, 0xF4ECDC,
            sepiaHL, @[@"#EAD278", @"#B9D8B4", @"#B3CCE0", @"#E5B5B2"],
            YES);

        /* 2: E-Ink Matte (Canvas #E6E4DE, Elevated #ECEAE4, Hairline #C9C6BE, Ink #1A1A1A, Muted #555450, Accent #222222) */
        const uint32_t einkHL[4] = { 0xD4D2CA, 0xC2C8BE, 0xBEC6CE, 0xD2C0BE };
        K93Theme *eink = k93_makeTheme(
            K93ThemeModeEInk, @"E-Ink Matte", @"E-Ink",
            0xE6E4DE, 0xECEAE4, 0xC9C6BE, 0x1A1A1A, 0x555450, 0x222222,
            0xDCDAD3, 0xDAD8D0, 0x222222, 0xECEAE4,
            einkHL, @[@"#D4D2CA", @"#C2C8BE", @"#BEC6CE", @"#D2C0BE"],
            YES);

        /* 3: Night IPS Slate (Canvas #16181C, Elevated #1E2127, Hairline #2C3038, Ink #C8CCD2, Muted #888E99, Accent #7BA8C7) */
        const uint32_t nightHL[4] = { 0x4D4524, 0x26422C, 0x243B4F, 0x4D2A2E };
        K93Theme *night = k93_makeTheme(
            K93ThemeModeNight, @"Night IPS", @"Night",
            0x16181C, 0x1E2127, 0x2C3038, 0xC8CCD2, 0x888E99, 0x7BA8C7,
            0x232730, 0x262A33, 0x7BA8C7, 0x16181C,
            nightHL, @[@"#4D4524", @"#26422C", @"#243B4F", @"#4D2A2E"],
            NO);

        /* 4: Warm Night (Canvas #181715, Elevated #211F1C, Hairline #302D28, Ink #CBC4B8, Muted #8E877D, Accent #C49A6C) */
        const uint32_t warmNightHL[4] = { 0x4D4322, 0x294028, 0x26394A, 0x4B292B };
        K93Theme *warmNight = k93_makeTheme(
            K93ThemeModeWarmNight, @"Warm Night", @"Warm",
            0x181715, 0x211F1C, 0x302D28, 0xCBC4B8, 0x8E877D, 0xC49A6C,
            0x26231F, 0x2A2722, 0xC49A6C, 0x181715,
            warmNightHL, @[@"#4D4322", @"#294028", @"#26394A", @"#4B292B"],
            NO);

        cached = @[day, sepia, eink, night, warmNight];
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
        [self themeForMode:K93ThemeModeNight],
        [self themeForMode:K93ThemeModeWarmNight]
    ];
}

+ (K93ThemeMode)savedGlobalThemeMode {
    NSInteger raw = [[NSUserDefaults standardUserDefaults] integerForKey:kK93GlobalThemeDefaultsKey];
    if (raw < K93ThemeModeDay || raw > K93ThemeModeWarmNight) {
        return K93ThemeModeDay;
    }
    return (K93ThemeMode)raw;
}

+ (void)setSavedGlobalThemeMode:(K93ThemeMode)mode {
    NSInteger clamped = (NSInteger)mode;
    if (clamped < K93ThemeModeDay || clamped > K93ThemeModeWarmNight) {
        clamped = K93ThemeModeDay;
    }
    [[NSUserDefaults standardUserDefaults] setInteger:clamped forKey:kK93GlobalThemeDefaultsKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:K93ThemeDidChangeNotification object:nil];
}

+ (instancetype)currentGlobalTheme {
    return [self themeForMode:[self savedGlobalThemeMode]];
}

- (UIColor *)elevatedColorWithAlpha:(CGFloat)alpha {
    CGFloat clamped = MAX(0.0, MIN(1.0, alpha));
    return [self.elevatedColor colorWithAlphaComponent:clamped];
}

- (void)applyToTextLayoutConfig:(K93TextLayoutConfig *)config {
    if (!config) return;
    config.themeMode = self.mode;
    config.textColor = self.inkColor;
    config.backgroundColor = self.canvasColor;
    config.accentColor = self.accentColor;
    config.codeBackgroundColor = self.codeBackgroundColor;
    config.mutedTextColor = self.mutedColor;
}

@end
