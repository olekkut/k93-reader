#import "K93Theme.h"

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
@property (nonatomic, assign, readwrite) UIStatusBarStyle statusBarStyle;
@property (nonatomic, assign, readwrite) BOOL isDark;
@end

@implementation K93Theme

+ (instancetype)themeForMode:(K93ThemeMode)mode {
    static NSArray<K93Theme *> *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        /* 0: Day Paper */
        K93Theme *day = [[K93Theme alloc] init];
        day.mode = K93ThemeModeDay;
        day.displayName = @"Day";
        day.backgroundColor = k93_rgb(250, 249, 245, 1.0);
        day.surfaceColor = k93_rgb(255, 255, 255, 1.0);
        day.textColor = k93_rgb(28, 28, 30, 1.0);
        day.secondaryTextColor = k93_rgb(108, 108, 112, 1.0);
        day.accentColor = k93_rgb(35, 92, 198, 1.0);
        day.borderColor = k93_rgb(220, 217, 210, 1.0);
        day.chromeBackgroundColor = k93_rgb(246, 244, 238, 0.96);
        day.codeBackgroundColor = k93_rgb(238, 236, 230, 1.0);
        day.highlightColor = k93_rgb(255, 230, 128, 0.55);
        day.statusBarStyle = UIStatusBarStyleDefault;
        day.isDark = NO;

        /* 1: Warm Sepia */
        K93Theme *sepia = [[K93Theme alloc] init];
        sepia.mode = K93ThemeModeSepia;
        sepia.displayName = @"Sepia";
        sepia.backgroundColor = k93_rgb(244, 234, 213, 1.0);
        sepia.surfaceColor = k93_rgb(250, 242, 224, 1.0);
        sepia.textColor = k93_rgb(66, 46, 28, 1.0);
        sepia.secondaryTextColor = k93_rgb(128, 102, 74, 1.0);
        sepia.accentColor = k93_rgb(156, 86, 36, 1.0);
        sepia.borderColor = k93_rgb(216, 200, 174, 1.0);
        sepia.chromeBackgroundColor = k93_rgb(237, 225, 200, 0.96);
        sepia.codeBackgroundColor = k93_rgb(231, 218, 192, 1.0);
        sepia.highlightColor = k93_rgb(242, 201, 102, 0.55);
        sepia.statusBarStyle = UIStatusBarStyleDefault;
        sepia.isDark = NO;

        /* 2: E-Ink High Contrast */
        K93Theme *eink = [[K93Theme alloc] init];
        eink.mode = K93ThemeModeEInk;
        eink.displayName = @"E-Ink";
        eink.backgroundColor = k93_rgb(255, 255, 255, 1.0);
        eink.surfaceColor = k93_rgb(255, 255, 255, 1.0);
        eink.textColor = k93_rgb(0, 0, 0, 1.0);
        eink.secondaryTextColor = k93_rgb(64, 64, 64, 1.0);
        eink.accentColor = k93_rgb(0, 0, 0, 1.0);
        eink.borderColor = k93_rgb(180, 180, 180, 1.0);
        eink.chromeBackgroundColor = k93_rgb(255, 255, 255, 0.98);
        eink.codeBackgroundColor = k93_rgb(240, 240, 240, 1.0);
        eink.highlightColor = k93_rgb(210, 210, 210, 0.65);
        eink.statusBarStyle = UIStatusBarStyleDefault;
        eink.isDark = NO;

        /* 3: Night Dark */
        K93Theme *night = [[K93Theme alloc] init];
        night.mode = K93ThemeModeNight;
        night.displayName = @"Night";
        night.backgroundColor = k93_rgb(18, 19, 22, 1.0);
        night.surfaceColor = k93_rgb(28, 30, 35, 1.0);
        night.textColor = k93_rgb(216, 214, 208, 1.0);
        night.secondaryTextColor = k93_rgb(142, 146, 154, 1.0);
        night.accentColor = k93_rgb(104, 158, 252, 1.0);
        night.borderColor = k93_rgb(50, 54, 62, 1.0);
        night.chromeBackgroundColor = k93_rgb(24, 26, 30, 0.96);
        night.codeBackgroundColor = k93_rgb(34, 37, 44, 1.0);
        night.highlightColor = k93_rgb(176, 144, 42, 0.45);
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
