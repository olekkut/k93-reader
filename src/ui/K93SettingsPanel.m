#import "K93SettingsPanel.h"
#import "K93Theme.h"
#import "K93FontManager.h"
#import "K93ReaderChrome.h"
#import "K93GlassAssetFactory.h"
#import "K93PageStageController.h"
#import <math.h>

static const CGFloat kK93SettingsCardW = 542.0;
static const CGFloat kK93SettingsCardH = 268.0;

static UIFont *k93_spFontMedium(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue-Medium" size:size] ?: [UIFont boldSystemFontOfSize:size];
}

static UIFont *k93_spFontBold(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue-Bold" size:size] ?: [UIFont boldSystemFontOfSize:size];
}

static UIImage *k93_spSunIcon(CGFloat size) {
    CGFloat s = floor(size);
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(s, s), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, s > 18.0 ? 1.6 : 1.3);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    CGFloat c = s * 0.5;
    CGFloat r = s * 0.20;
    CGContextFillEllipseInRect(ctx, CGRectMake(c - r, c - r, r * 2.0, r * 2.0));

    CGFloat innerR = s * 0.31;
    CGFloat outerR = s * 0.44;
    for (int i = 0; i < 8; i++) {
        CGFloat angle = (CGFloat)i * (CGFloat)(M_PI / 4.0);
        CGContextMoveToPoint(ctx, c + cos(angle) * innerR, c + sin(angle) * innerR);
        CGContextAddLineToPoint(ctx, c + cos(angle) * outerR, c + sin(angle) * outerR);
    }
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_spCloseIcon(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(16.0, 16.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.8);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextMoveToPoint(ctx, 3.5, 3.5);
    CGContextAddLineToPoint(ctx, 12.5, 12.5);
    CGContextMoveToPoint(ctx, 12.5, 3.5);
    CGContextAddLineToPoint(ctx, 3.5, 12.5);
    CGContextStrokePath(ctx);
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@interface K93SettingsPanel ()
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, assign) K93SettingsPanelMode mode;
@property (nonatomic, weak, nullable) UIViewController *hostPresenter;
@property (nonatomic, assign) K93ThemeMode lastLightThemeMode;

/* Row 1: Stepper / Fit group + Scroll pill + Night pill + Close circle */
@property (nonatomic, strong) UIView *leftGroupContainer;
@property (nonatomic, strong) UIButton *leftPrimaryButton;
@property (nonatomic, strong) UIView *leftGroupDivider;
@property (nonatomic, strong) UIButton *leftSecondaryButton;

@property (nonatomic, strong) UIButton *scrollToggleButton;
@property (nonatomic, strong) UIView *scrollUnderline;
@property (nonatomic, strong) UIButton *nightToggleButton;
@property (nonatomic, strong) UIView *nightUnderline;
@property (nonatomic, strong) UIButton *closeButton;

/* Row 2: Brightness slider */
@property (nonatomic, strong) UIImageView *brightLowIcon;
@property (nonatomic, strong) UISlider *brightnessSlider;
@property (nonatomic, strong) UIImageView *brightHighIcon;

/* Row 3: Five 94x68 visual Aa theme preview cards */
@property (nonatomic, strong) NSMutableArray<UIButton *> *themeCardButtons;

/* Row 4: Line Guide trigger + wide Customize button */
@property (nonatomic, strong) UIButton *lineGuideButton;
@property (nonatomic, strong) UIButton *customizeButton;
@end

@implementation K93SettingsPanel

- (instancetype)initWithSettings:(K93BookSettings *)settings mode:(K93SettingsPanelMode)mode {
    K93Theme *theme = [K93Theme themeForMode:(settings ? settings.themeMode : [K93Theme savedGlobalThemeMode])];
    self = [super initWithTheme:theme];
    if (self) {
        _settings = settings ? [settings copy] : [K93BookSettings defaultSettingsForBookId:0];
        _settings.fontFamily = [K93FontManager normalizedFontFamily:_settings.fontFamily];
        if (_settings.scanContrast < 1.0 || _settings.scanContrast > 2.0) _settings.scanContrast = 1.0;
        if (_settings.scanWhiteClip < 200 || _settings.scanWhiteClip > 255) _settings.scanWhiteClip = 255;
        if (_settings.paragraphSpacing < 0.0 || _settings.paragraphSpacing > 1.2) _settings.paragraphSpacing = 0.4;
        if (_settings.firstLineIndent < 0.0 || _settings.firstLineIndent > 48.0) _settings.firstLineIndent = 0.0;
        _mode = mode;
        _showProgressBar = YES;
        _rememberPerBook = _settings.rememberPerBook;
        _tapProfile = [K93ReaderChrome savedTapProfile];
        _rightEdgeGesture = [K93ReaderChrome savedRightEdgeGesture];
        _pageTurnMode = [K93PageStageController savedPageTurnMode];
        _lineGuideLevel = [K93LineGuideOverlayView savedLineGuideLevel];
        _lastLightThemeMode = theme.isDark ? K93ThemeModeDay : theme.mode;
        _themeCardButtons = [NSMutableArray arrayWithCapacity:5];
    }
    return self;
}

- (void)setRememberPerBook:(BOOL)rememberPerBook {
    _rememberPerBook = rememberPerBook;
    self.settings.rememberPerBook = rememberPerBook;
}

- (void)setPageTurnMode:(K93PageTurnMode)pageTurnMode {
    _pageTurnMode = k93_page_turn_mode_normalize((int32_t)pageTurnMode);
    if (self.isViewLoaded) {
        [self updateQuickToggleStates];
    }
}

- (void)setLineGuideLevel:(K93LineGuideLevel)lineGuideLevel {
    _lineGuideLevel = [K93LineGuideOverlayView normalizeLevel:(NSInteger)lineGuideLevel];
    if (self.isViewLoaded) {
        [self updateLineGuideButtonTitle];
    }
}

- (BOOL)usesPopoverGlassStyle {
    return NO; /* Sheet card 9-slice specular glass */
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    CGFloat cardW = floor(MIN(kK93SettingsCardW, MAX(300.0, w - 32.0)));
    CGFloat cardH = kK93SettingsCardH;
    CGFloat x = floor((w - cardW) * 0.5);
    CGFloat y = floor(MAX(28.0, h - keyboardOverlap - cardH - 16.0));
    return CGRectMake(x, y, cardW, cardH);
}

#pragma mark - Presentation Helpers (Backwards-Compatible)

- (void)presentAsPopoverFromViewController:(UIViewController *)presenter
                                sourceView:(UIView *)sourceView
                                sourceRect:(CGRect)sourceRect {
    (void)sourceRect;
    if (!presenter) return;
    self.hostPresenter = presenter;
    self.backdropSourceView = sourceView ?: presenter.view;
    [self presentFromViewController:presenter completion:nil];
}

- (void)presentAsFloatingCardFromViewController:(UIViewController *)presenter
                                     anchorRect:(CGRect)anchorRect {
    [self presentAsPopoverFromViewController:presenter
                                  sourceView:presenter.view
                                  sourceRect:anchorRect];
}

- (void)dismissFloatingCardAnimated:(BOOL)animated {
    if (animated) {
        [self dismissOverlayWithCompletion:nil];
    } else {
        self.frostedBackdropImageView.image = nil;
        [self dismissViewControllerAnimated:NO completion:nil];
    }
}

#pragma mark - View Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];

    UIView *card = self.cardContainerView;

    /* Row 1: Left grouped pill ([ A- | A+ ] or [ Fit Width | Fit Page ]) */
    self.leftGroupContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.leftGroupContainer.layer.cornerRadius = 12.0;
    self.leftGroupContainer.layer.borderWidth = 1.0;
    self.leftGroupContainer.clipsToBounds = YES;
    [card addSubview:self.leftGroupContainer];

    self.leftPrimaryButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.leftSecondaryButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.leftGroupDivider = [[UIView alloc] initWithFrame:CGRectZero];

    if (self.mode == K93SettingsPanelModeText) {
        [self.leftPrimaryButton setTitle:@"A-" forState:UIControlStateNormal];
        self.leftPrimaryButton.titleLabel.font = k93_spFontBold(15.0);
        self.leftPrimaryButton.accessibilityLabel = @"Decrease text size";
        [self.leftPrimaryButton addTarget:self action:@selector(handleFontDecTapped) forControlEvents:UIControlEventTouchUpInside];

        [self.leftSecondaryButton setTitle:@"A+" forState:UIControlStateNormal];
        self.leftSecondaryButton.titleLabel.font = k93_spFontBold(18.0);
        self.leftSecondaryButton.accessibilityLabel = @"Increase text size";
        [self.leftSecondaryButton addTarget:self action:@selector(handleFontIncTapped) forControlEvents:UIControlEventTouchUpInside];
    } else {
        [self.leftPrimaryButton setTitle:@"Fit Width" forState:UIControlStateNormal];
        self.leftPrimaryButton.titleLabel.font = k93_spFontMedium(13.0);
        [self.leftPrimaryButton addTarget:self action:@selector(handleFitWidthTapped) forControlEvents:UIControlEventTouchUpInside];

        [self.leftSecondaryButton setTitle:@"Fit Page" forState:UIControlStateNormal];
        self.leftSecondaryButton.titleLabel.font = k93_spFontMedium(13.0);
        [self.leftSecondaryButton addTarget:self action:@selector(handleFitPageTapped) forControlEvents:UIControlEventTouchUpInside];
    }

    [self.leftGroupContainer addSubview:self.leftPrimaryButton];
    [self.leftGroupContainer addSubview:self.leftGroupDivider];
    [self.leftGroupContainer addSubview:self.leftSecondaryButton];

    /* Row 1: Quick pills [ Scroll ] and [ Night ] */
    self.scrollToggleButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.scrollToggleButton setTitle:@"Scroll" forState:UIControlStateNormal];
    self.scrollToggleButton.titleLabel.font = k93_spFontMedium(14.0);
    self.scrollToggleButton.layer.cornerRadius = 12.0;
    self.scrollToggleButton.layer.borderWidth = 1.0;
    self.scrollToggleButton.clipsToBounds = YES;
    [self.scrollToggleButton addTarget:self action:@selector(handleScrollToggleTapped) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.scrollToggleButton];

    self.scrollUnderline = [[UIView alloc] initWithFrame:CGRectZero];
    self.scrollUnderline.userInteractionEnabled = NO;
    [self.scrollToggleButton addSubview:self.scrollUnderline];

    self.nightToggleButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.nightToggleButton setTitle:@"Night" forState:UIControlStateNormal];
    self.nightToggleButton.titleLabel.font = k93_spFontMedium(14.0);
    self.nightToggleButton.layer.cornerRadius = 12.0;
    self.nightToggleButton.layer.borderWidth = 1.0;
    self.nightToggleButton.clipsToBounds = YES;
    [self.nightToggleButton addTarget:self action:@selector(handleNightToggleTapped) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.nightToggleButton];

    self.nightUnderline = [[UIView alloc] initWithFrame:CGRectZero];
    self.nightUnderline.userInteractionEnabled = NO;
    [self.nightToggleButton addSubview:self.nightUnderline];

    /* Row 1: Circular Close button (44x44) */
    self.closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.closeButton setImage:k93_spCloseIcon() forState:UIControlStateNormal];
    self.closeButton.accessibilityLabel = @"Close";
    [self.closeButton addTarget:self action:@selector(handleCloseTapped) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.closeButton];

    /* Row 2: Brightness slider */
    self.brightLowIcon = [[UIImageView alloc] initWithImage:k93_spSunIcon(16.0)];
    self.brightLowIcon.contentMode = UIViewContentModeCenter;
    [card addSubview:self.brightLowIcon];

    self.brightnessSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.brightnessSlider.minimumValue = 0.02f;
    self.brightnessSlider.maximumValue = 1.0f;
    self.brightnessSlider.value = (float)[UIScreen mainScreen].brightness;
    [self.brightnessSlider addTarget:self action:@selector(handleBrightnessChanged:) forControlEvents:UIControlEventValueChanged];
    [card addSubview:self.brightnessSlider];

    self.brightHighIcon = [[UIImageView alloc] initWithImage:k93_spSunIcon(22.0)];
    self.brightHighIcon.contentMode = UIViewContentModeCenter;
    [card addSubview:self.brightHighIcon];

    /* Row 3: Five 94x68 visual Aa theme preview cards */
    NSArray<K93Theme *> *allThemes = [K93Theme allThemes];
    UIFont *aaPreviewFont = [UIFont fontWithName:@"Georgia-Bold" size:20.0] ?: k93_spFontBold(20.0);
    for (K93Theme *t in allThemes) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = (NSInteger)t.mode;
        btn.backgroundColor = t.canvasColor;
        btn.layer.cornerRadius = 10.0;
        btn.layer.borderWidth = 1.0;
        btn.accessibilityLabel = t.displayName;
        [btn addTarget:self action:@selector(handleThemeCardTapped:) forControlEvents:UIControlEventTouchUpInside];

        UILabel *aaLbl = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 10.0, 94.0, 26.0)];
        aaLbl.text = @"Aa";
        aaLbl.font = aaPreviewFont;
        aaLbl.textColor = t.inkColor;
        aaLbl.textAlignment = NSTextAlignmentCenter;
        aaLbl.userInteractionEnabled = NO;
        aaLbl.tag = 901;
        [btn addSubview:aaLbl];

        UILabel *nameLbl = [[UILabel alloc] initWithFrame:CGRectMake(4.0, 42.0, 86.0, 16.0)];
        nameLbl.text = t.shortDisplayName;
        nameLbl.font = k93_spFontMedium(11.0);
        nameLbl.textColor = t.mutedColor;
        nameLbl.textAlignment = NSTextAlignmentCenter;
        nameLbl.userInteractionEnabled = NO;
        nameLbl.tag = 902;
        [btn addSubview:nameLbl];

        [card addSubview:btn];
        [self.themeCardButtons addObject:btn];
    }

    /* Row 4: Line Guide trigger + wide Customize button */
    self.lineGuideButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.lineGuideButton.titleLabel.font = k93_spFontMedium(13.5);
    self.lineGuideButton.layer.cornerRadius = 12.0;
    self.lineGuideButton.layer.borderWidth = 1.0;
    [self.lineGuideButton addTarget:self action:@selector(handleLineGuideTapped) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.lineGuideButton];

    self.customizeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.customizeButton setTitle:@"Customize" forState:UIControlStateNormal];
    self.customizeButton.titleLabel.font = k93_spFontBold(14.5);
    self.customizeButton.layer.cornerRadius = 12.0;
    self.customizeButton.layer.borderWidth = 1.0;
    [self.customizeButton addTarget:self action:@selector(handleCustomizeTapped) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:self.customizeButton];

    [self applyTheme:self.theme];
    [self updateLineGuideButtonTitle];
}

#pragma mark - Integer-Snapped Layout (542 x 268 px)

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat cw = CGRectGetWidth(self.cardContainerView.bounds);
    if (cw < 200.0) return;

    CGFloat pad = 16.0;
    CGFloat iw = floor(cw - pad * 2.0); /* 510 px on 542 px card */

    /* Row 1 (y=16, h=44) */
    CGFloat r1Y = 16.0;
    CGFloat r1H = 44.0;
    CGFloat closeW = 44.0;
    CGFloat gap = 10.0;
    CGFloat closeGap = 12.0;
    CGFloat pillW = floor(MIN(108.0, (iw - closeW - closeGap - gap * 2.0) * 0.24));
    CGFloat leftW = floor(iw - closeW - closeGap - pillW * 2.0 - gap * 2.0);

    self.leftGroupContainer.frame = CGRectMake(pad, r1Y, leftW, r1H);
    CGFloat halfLeft = floor((leftW - 1.0) * 0.5);
    self.leftPrimaryButton.frame = CGRectMake(0.0, 0.0, halfLeft, r1H);
    self.leftGroupDivider.frame = CGRectMake(halfLeft, 8.0, 1.0, r1H - 16.0);
    self.leftSecondaryButton.frame = CGRectMake(halfLeft + 1.0, 0.0, leftW - halfLeft - 1.0, r1H);

    CGFloat scrollX = pad + leftW + gap;
    self.scrollToggleButton.frame = CGRectMake(scrollX, r1Y, pillW, r1H);
    self.scrollUnderline.frame = CGRectMake(16.0, r1H - 3.0, MAX(12.0, pillW - 32.0), 2.0);

    CGFloat nightX = scrollX + pillW + gap;
    self.nightToggleButton.frame = CGRectMake(nightX, r1Y, pillW, r1H);
    self.nightUnderline.frame = CGRectMake(16.0, r1H - 3.0, MAX(12.0, pillW - 32.0), 2.0);

    self.closeButton.frame = CGRectMake(cw - pad - closeW, r1Y, closeW, r1H);

    /* Row 2 (y=72, h=36): Brightness slider */
    CGFloat r2Y = 72.0;
    CGFloat r2H = 36.0;
    self.brightLowIcon.frame = CGRectMake(pad, r2Y, 24.0, r2H);
    self.brightHighIcon.frame = CGRectMake(cw - pad - 24.0, r2Y, 24.0, r2H);
    self.brightnessSlider.frame = CGRectMake(pad + 32.0, r2Y, MAX(80.0, iw - 64.0), r2H);

    /* Row 3 (y=120, h=68): Five 94x68 visual Aa theme cards (5*94 + 4*10 = 510) */
    CGFloat r3Y = 120.0;
    CGFloat cardH = 68.0;
    NSUInteger count = self.themeCardButtons.count;
    if (count > 0) {
        CGFloat tGap = 10.0;
        CGFloat tW = floor((iw - tGap * (CGFloat)(count - 1)) / (CGFloat)count);
        CGFloat totalTW = tW * (CGFloat)count + tGap * (CGFloat)(count - 1);
        CGFloat startX = floor((cw - totalTW) * 0.5);
        for (NSUInteger i = 0; i < count; i++) {
            UIButton *b = self.themeCardButtons[i];
            b.frame = CGRectMake(startX + (CGFloat)i * (tW + tGap), r3Y, tW, cardH);
            UILabel *aa = (UILabel *)[b viewWithTag:901];
            UILabel *nm = (UILabel *)[b viewWithTag:902];
            aa.frame = CGRectMake(0.0, 10.0, tW, 26.0);
            nm.frame = CGRectMake(2.0, 42.0, tW - 4.0, 16.0);
        }
    }

    /* Row 4 (y=204, h=44): Line Guide trigger (210px) + wide Customize button (290px) */
    CGFloat r4Y = 204.0;
    CGFloat r4H = 44.0;
    CGFloat lgW = floor(MIN(210.0, iw * 0.42));
    CGFloat custX = pad + lgW + gap;
    CGFloat custW = floor(iw - lgW - gap);
    self.lineGuideButton.frame = CGRectMake(pad, r4Y, lgW, r4H);
    self.customizeButton.frame = CGRectMake(custX, r4Y, custW, r4H);
}

#pragma mark - Theme & State Styling

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    if (!theme) return;

    UIColor *controlBg = theme.activePillFillColor;
    UIColor *borderCol = theme.outerBorderColor;

    self.leftGroupContainer.backgroundColor = controlBg;
    self.leftGroupContainer.layer.borderColor = borderCol.CGColor;
    self.leftGroupDivider.backgroundColor = borderCol;
    [self.leftPrimaryButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
    [self.leftSecondaryButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];

    [self.closeButton setBackgroundImage:[K93GlassAssetFactory circleButtonImageForTheme:theme]
                                forState:UIControlStateNormal];
    self.closeButton.tintColor = theme.primaryOnGlassColor;

    self.brightLowIcon.tintColor = theme.secondaryOnGlassColor;
    self.brightHighIcon.tintColor = theme.secondaryOnGlassColor;
    self.brightnessSlider.minimumTrackTintColor = theme.accentOnGlassColor;
    self.brightnessSlider.maximumTrackTintColor = borderCol;

    for (UIButton *b in self.themeCardButtons) {
        BOOL sel = (b.tag == (NSInteger)self.settings.themeMode);
        b.layer.borderWidth = sel ? 2.0 : 1.0;
        b.layer.borderColor = sel ? theme.accentOnGlassColor.CGColor : borderCol.CGColor;
    }

    self.lineGuideButton.backgroundColor = controlBg;
    self.lineGuideButton.layer.borderColor = borderCol.CGColor;
    [self.lineGuideButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];

    self.customizeButton.backgroundColor = theme.accentOnGlassColor;
    self.customizeButton.layer.borderColor = theme.accentOnGlassColor.CGColor;
    [self.customizeButton setTitleColor:theme.onAccentButtonColor forState:UIControlStateNormal];

    [self updateQuickToggleStates];
}

- (void)updateQuickToggleStates {
    K93Theme *theme = self.theme;
    if (!theme) return;

    BOOL scrollActive = (self.pageTurnMode == K93PageTurnModeScroll);
    self.scrollToggleButton.backgroundColor = scrollActive ? theme.activePillFillColor : [UIColor clearColor];
    self.scrollToggleButton.layer.borderColor = scrollActive ? theme.accentOnGlassColor.CGColor : theme.outerBorderColor.CGColor;
    [self.scrollToggleButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
    self.scrollUnderline.backgroundColor = theme.accentOnGlassColor;
    self.scrollUnderline.hidden = !scrollActive;

    BOOL nightActive = theme.isDark;
    self.nightToggleButton.backgroundColor = nightActive ? theme.activePillFillColor : [UIColor clearColor];
    self.nightToggleButton.layer.borderColor = nightActive ? theme.accentOnGlassColor.CGColor : theme.outerBorderColor.CGColor;
    [self.nightToggleButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
    self.nightUnderline.backgroundColor = theme.accentOnGlassColor;
    self.nightUnderline.hidden = !nightActive;

    if (self.mode != K93SettingsPanelModeText) {
        BOOL fitW = (self.settings.pdfCropMode == K93PDFCropModeFitWidth);
        BOOL fitP = (self.settings.pdfCropMode == K93PDFCropModeFitPage ||
                     self.settings.pdfCropMode == K93PDFCropModeNone);
        [self.leftPrimaryButton setTitleColor:(fitW ? theme.accentOnGlassColor : theme.primaryOnGlassColor)
                                     forState:UIControlStateNormal];
        [self.leftSecondaryButton setTitleColor:(fitP ? theme.accentOnGlassColor : theme.primaryOnGlassColor)
                                       forState:UIControlStateNormal];
    }
}

- (void)updateLineGuideButtonTitle {
    NSString *shortName = [K93LineGuideOverlayView shortDisplayNameForLevel:self.lineGuideLevel];
    [self.lineGuideButton setTitle:[NSString stringWithFormat:@"Line Guide: %@", shortName]
                          forState:UIControlStateNormal];
}

- (void)emitSettingsChanged {
    [self updateQuickToggleStates];
    if (self.onSettingsChanged) {
        self.onSettingsChanged([self.settings copy]);
    }
}

#pragma mark - Actions

- (void)handleCloseTapped {
    [self dismissOverlayWithCompletion:nil];
}

- (void)handleFontDecTapped {
    CGFloat next = MAX(12.0, round(self.settings.fontSize - 1.0));
    if (fabs(next - self.settings.fontSize) < 0.5) return;
    self.settings.fontSize = next;
    [self emitSettingsChanged];
}

- (void)handleFontIncTapped {
    CGFloat next = MIN(34.0, round(self.settings.fontSize + 1.0));
    if (fabs(next - self.settings.fontSize) < 0.5) return;
    self.settings.fontSize = next;
    [self emitSettingsChanged];
}

- (void)handleFitWidthTapped {
    self.settings.pdfCropMode = K93PDFCropModeFitWidth;
    self.settings.cropMode = (NSInteger)K93PDFCropModeFitWidth;
    [self emitSettingsChanged];
}

- (void)handleFitPageTapped {
    self.settings.pdfCropMode = K93PDFCropModeFitPage;
    self.settings.cropMode = (NSInteger)K93PDFCropModeFitPage;
    [self emitSettingsChanged];
}

- (void)handleScrollToggleTapped {
    K93PageTurnMode nextMode = (self.pageTurnMode == K93PageTurnModeScroll)
        ? K93PageTurnModeSlide
        : K93PageTurnModeScroll;
    self.pageTurnMode = nextMode;
    [K93PageStageController setSavedPageTurnMode:nextMode];
    if (self.onPageTurnModeChanged) {
        self.onPageTurnModeChanged(nextMode);
    }
}

- (void)handleNightToggleTapped {
    K93Theme *cur = [K93Theme themeForMode:self.settings.themeMode];
    K93ThemeMode nextMode;
    if (cur.isDark) {
        nextMode = self.lastLightThemeMode;
    } else {
        self.lastLightThemeMode = cur.mode;
        nextMode = K93ThemeModeNight;
    }
    [self switchToThemeMode:nextMode];
}

- (void)handleThemeCardTapped:(UIButton *)sender {
    K93ThemeMode mode = (K93ThemeMode)sender.tag;
    K93Theme *t = [K93Theme themeForMode:mode];
    if (!t.isDark) {
        self.lastLightThemeMode = mode;
    }
    [self switchToThemeMode:mode];
}

- (void)switchToThemeMode:(K93ThemeMode)mode {
    self.settings.themeMode = mode;
    K93Theme *newTheme = [K93Theme themeForMode:mode];
    [self applyTheme:newTheme];
    [self emitSettingsChanged];
}

- (void)handleBrightnessChanged:(UISlider *)slider {
    [UIScreen mainScreen].brightness = (CGFloat)slider.value;
}

- (void)handleLineGuideTapped {
    CGRect rect = [self.lineGuideButton convertRect:self.lineGuideButton.bounds toView:self.view];
    __weak typeof(self) weakSelf = self;
    [K93LineGuideOverlayView presentLevelMenuFrom:self
                                     currentLevel:self.lineGuideLevel
                                       sourceView:self.view
                                       sourceRect:rect
                                            theme:self.theme
                                         onSelect:^(K93LineGuideLevel level) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.lineGuideLevel = level;
        if (s.onLineGuideLevelChanged) {
            s.onLineGuideLevelChanged(level);
        }
    }];
}

- (void)handleCustomizeTapped {
    UIViewController *presenter = self.hostPresenter ?: self.presentingViewController;
    if (!presenter) return;

    K93BookSettings *settingsCopy = [self.settings copy];
    K93SettingsPanelMode panelMode = self.mode;
    K93PageTurnMode turnMode = self.pageTurnMode;
    K93LineGuideLevel lgLevel = self.lineGuideLevel;
    BOOL showProg = self.showProgressBar;
    BOOL remPerBook = self.rememberPerBook;
    K93TapProfile tapProf = self.tapProfile;
    K93RightEdgeGesture rightEdge = self.rightEdgeGesture;

    K93SettingsChangedBlock settingsCb = [self.onSettingsChanged copy];
    void (^progCb)(BOOL) = [self.onProgressBarChanged copy];
    void (^remCb)(BOOL) = [self.onRememberPerBookChanged copy];
    void (^cropCb)(void) = [self.onRequestManualCrop copy];
    void (^resetCb)(void) = [self.onResetStudySettings copy];
    void (^tapCb)(K93TapProfile) = [self.onTapProfileChanged copy];
    void (^edgeCb)(K93RightEdgeGesture) = [self.onRightEdgeGestureChanged copy];
    void (^turnCb)(K93PageTurnMode) = [self.onPageTurnModeChanged copy];
    void (^lgCb)(K93LineGuideLevel) = [self.onLineGuideLevelChanged copy];

    [self dismissOverlayWithCompletion:^{
        K93CustomizeSheetViewController *sheet =
            [[K93CustomizeSheetViewController alloc] initWithSettings:settingsCopy mode:panelMode];
        sheet.pageTurnMode = turnMode;
        sheet.showProgressBar = showProg;
        sheet.rememberPerBook = remPerBook;
        sheet.tapProfile = tapProf;
        sheet.rightEdgeGesture = rightEdge;
        sheet.onSettingsChanged = settingsCb;
        sheet.onProgressBarChanged = progCb;
        sheet.onRememberPerBookChanged = remCb;
        sheet.onRequestManualCrop = cropCb;
        sheet.onResetStudySettings = resetCb;
        sheet.onTapProfileChanged = tapCb;
        sheet.onRightEdgeGestureChanged = edgeCb;
        sheet.onPageTurnModeChanged = turnCb;
        sheet.onBackToThemesAndSettings = ^(K93BookSettings *latestSettings) {
            K93SettingsPanel *reopen = [[K93SettingsPanel alloc] initWithSettings:latestSettings mode:panelMode];
            reopen.pageTurnMode = [K93PageStageController savedPageTurnMode];
            reopen.lineGuideLevel = lgLevel;
            reopen.showProgressBar = showProg;
            reopen.rememberPerBook = latestSettings.rememberPerBook;
            reopen.tapProfile = [K93ReaderChrome savedTapProfile];
            reopen.rightEdgeGesture = [K93ReaderChrome savedRightEdgeGesture];
            reopen.onSettingsChanged = settingsCb;
            reopen.onProgressBarChanged = progCb;
            reopen.onRememberPerBookChanged = remCb;
            reopen.onRequestManualCrop = cropCb;
            reopen.onResetStudySettings = resetCb;
            reopen.onTapProfileChanged = tapCb;
            reopen.onRightEdgeGestureChanged = edgeCb;
            reopen.onPageTurnModeChanged = turnCb;
            reopen.onLineGuideLevelChanged = lgCb;
            [reopen presentAsFloatingCardFromViewController:presenter anchorRect:CGRectZero];
        };
        sheet.backdropSourceView = presenter.view;
        [sheet presentFromViewController:presenter completion:nil];
    }];
}

@end
