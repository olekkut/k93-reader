#import "K93SettingsPanel.h"
#import "K93Theme.h"
#import "K93CoreTextPaginator.h"
#import <math.h>

static UIImage *k93_settingsSunIcon(CGFloat size) {
    CGSize sz = CGSizeMake(size, size);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, size > 18.0 ? 1.6 : 1.3);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    CGFloat c = size * 0.5;
    CGFloat r = size * 0.20;
    CGContextFillEllipseInRect(ctx, CGRectMake(c - r, c - r, r * 2.0, r * 2.0));

    CGFloat innerR = size * 0.31;
    CGFloat outerR = size * 0.44;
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

@interface K93SettingsPanel () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, assign) K93SettingsPanelMode mode;
@property (nonatomic, assign) BOOL floatingPresentation;
@property (nonatomic, assign) CGRect anchorRect;
@property (nonatomic, assign) CGFloat anchorRightInset;

@property (nonatomic, strong) UIView *dimBackdropView;
@property (nonatomic, strong) UIView *cardShadowView;
@property (nonatomic, strong) UIView *cardContainerView;
@property (nonatomic, strong, nullable) UIVisualEffectView *cardBlurView;
@property (nonatomic, strong) UIView *cardTintView;
@property (nonatomic, assign) UIBlurEffectStyle activeBlurStyle;

@property (nonatomic, strong) UIView *tabHeaderView;
@property (nonatomic, strong) UISegmentedControl *tabSegmentControl;
@property (nonatomic, strong) UIView *tabDivider;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *displayContainer;
@property (nonatomic, strong) UIView *layoutContainer;

/* Display tab controls */
@property (nonatomic, strong) UIImageView *brightLowIcon;
@property (nonatomic, strong) UIImageView *brightHighIcon;
@property (nonatomic, strong) UISlider *brightnessSlider;
@property (nonatomic, strong) UILabel *brightnessValueLabel;

@property (nonatomic, strong) NSMutableArray<UIButton *> *themeButtons;
@property (nonatomic, strong) NSMutableArray<UIButton *> *fontButtons;
@property (nonatomic, strong) NSArray<NSString *> *fontFamilies;

@property (nonatomic, strong) UIView *fontSizePill;
@property (nonatomic, strong) UIButton *fontDecButton;
@property (nonatomic, strong) UILabel *fontSizeValueLabel;
@property (nonatomic, strong) UIButton *fontIncButton;
@property (nonatomic, strong) UISlider *fontSizeSlider;

@property (nonatomic, strong) UILabel *lineHeightValueLabel;
@property (nonatomic, strong) UISlider *lineHeightSlider;

@property (nonatomic, strong) UILabel *marginValueLabel;
@property (nonatomic, strong) UISlider *marginSlider;

@property (nonatomic, strong) UISegmentedControl *displayAlignmentControl;

/* Layout tab controls */
@property (nonatomic, strong) NSMutableArray<UIButton *> *pdfCropButtons;
@property (nonatomic, strong) UISwitch *pdfTwoColumnSwitch;
@property (nonatomic, strong) UISegmentedControl *directionControl;
@property (nonatomic, strong) UISwitch *spreadSwitch;
@property (nonatomic, strong) UISwitch *cbzAutoCropSwitch;
@property (nonatomic, strong) UISegmentedControl *layoutAlignmentControl;
@property (nonatomic, strong) UISwitch *footerSwitch;
@property (nonatomic, strong) UISwitch *progressBarSwitch;
@end

@implementation K93SettingsPanel

- (instancetype)initWithSettings:(K93BookSettings *)settings mode:(K93SettingsPanelMode)mode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _settings = [settings copy];
        _mode = mode;
        _showProgressBar = YES;
        _themeButtons = [NSMutableArray array];
        _fontButtons = [NSMutableArray array];
        _pdfCropButtons = [NSMutableArray array];
        _fontFamilies = [K93TextLayoutConfig availableFontFamilies];
        _activeBlurStyle = [K93Theme themeForMode:settings.themeMode].blurEffectStyle;
        self.title = @"Appearance & Layout";
    }
    return self;
}

- (void)presentAsFloatingCardFromViewController:(UIViewController *)presenter
                                     anchorRect:(CGRect)anchorRect {
    self.floatingPresentation = YES;
    self.anchorRect = anchorRect;
    CGFloat presenterW = CGRectGetWidth(presenter.view.bounds);
    if (presenterW > 1.0 && CGRectGetWidth(anchorRect) > 1.0) {
        self.anchorRightInset = MAX(12.0, presenterW - CGRectGetMaxX(anchorRect));
    } else {
        self.anchorRightInset = 14.0;
    }
    self.modalPresentationStyle = UIModalPresentationOverCurrentContext;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    [presenter presentViewController:self animated:NO completion:nil];
}

- (void)dismissFloatingCardAnimated:(BOOL)animated {
    if (!self.floatingPresentation) {
        [self dismissViewControllerAnimated:animated completion:nil];
        return;
    }
    if (!animated) {
        [self dismissViewControllerAnimated:NO completion:nil];
        return;
    }
    [UIView animateWithDuration:0.15 animations:^{
        self.dimBackdropView.alpha = 0.0;
        self.cardShadowView.alpha = 0.0;
        self.cardShadowView.transform = CGAffineTransformMakeScale(0.96, 0.96);
    } completion:^(BOOL finished) {
        (void)finished;
        [self dismissViewControllerAnimated:NO completion:nil];
    }];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    if (!self.floatingPresentation) {
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(closePanel)];
    }

    if (self.floatingPresentation) {
        self.view.backgroundColor = [UIColor clearColor];

        self.dimBackdropView = [[UIView alloc] initWithFrame:self.view.bounds];
        self.dimBackdropView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.16];
        self.dimBackdropView.alpha = 0.0;
        UITapGestureRecognizer *dismissTap =
            [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleBackdropTap:)];
        dismissTap.delegate = self;
        [self.dimBackdropView addGestureRecognizer:dismissTap];
        [self.view addSubview:self.dimBackdropView];

        self.cardShadowView = [[UIView alloc] initWithFrame:CGRectZero];
        self.cardShadowView.backgroundColor = [UIColor clearColor];
        self.cardShadowView.layer.shadowColor = [UIColor blackColor].CGColor;
        self.cardShadowView.layer.shadowOpacity = 0.24;
        self.cardShadowView.layer.shadowRadius = 18.0;
        self.cardShadowView.layer.shadowOffset = CGSizeMake(0.0, 8.0);
        self.cardShadowView.alpha = 0.0;
        [self.view addSubview:self.cardShadowView];

        self.cardContainerView = [[UIView alloc] initWithFrame:CGRectZero];
        self.cardContainerView.layer.cornerRadius = 14.0;
        self.cardContainerView.layer.borderWidth = 0.75;
        self.cardContainerView.clipsToBounds = YES;
        [self.cardShadowView addSubview:self.cardContainerView];

        self.cardTintView = [[UIView alloc] initWithFrame:CGRectZero];
        self.cardTintView.userInteractionEnabled = NO;
        [self.cardContainerView addSubview:self.cardTintView];
    } else {
        self.cardContainerView = self.view;
    }

    /* Segmented Tabs Header: Display | Layout */
    self.tabHeaderView = [[UIView alloc] initWithFrame:CGRectZero];
    self.tabSegmentControl = [[UISegmentedControl alloc] initWithItems:@[@"Display", @"Layout"]];
    self.tabSegmentControl.selectedSegmentIndex = 0;
    [self.tabSegmentControl addTarget:self action:@selector(tabChanged:) forControlEvents:UIControlEventValueChanged];
    [self.tabHeaderView addSubview:self.tabSegmentControl];

    self.tabDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.tabHeaderView addSubview:self.tabDivider];
    [self.cardContainerView addSubview:self.tabHeaderView];

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.showsVerticalScrollIndicator = YES;
    [self.cardContainerView addSubview:self.scrollView];

    self.displayContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.layoutContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.layoutContainer.hidden = YES;
    [self.scrollView addSubview:self.displayContainer];
    [self.scrollView addSubview:self.layoutContainer];

    [self buildDisplayControls];
    [self buildLayoutControls];
    [self applyCurrentThemeColors];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.floatingPresentation && self.cardShadowView.alpha < 0.99) {
        self.cardShadowView.transform = CGAffineTransformMakeScale(0.95, 0.95);
        [UIView animateWithDuration:0.18 animations:^{
            self.dimBackdropView.alpha = 1.0;
            self.cardShadowView.alpha = 1.0;
            self.cardShadowView.transform = CGAffineTransformIdentity;
        }];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutCardAndControls];
}

- (void)closePanel {
    [self dismissFloatingCardAnimated:YES];
}

- (void)handleBackdropTap:(UITapGestureRecognizer *)gr {
    (void)gr;
    [self dismissFloatingCardAnimated:YES];
}

- (UILabel *)sectionLabelInView:(UIView *)container text:(NSString *)text tag:(NSInteger)tag {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = text;
    lbl.font = [UIFont boldSystemFontOfSize:11.5];
    lbl.tag = tag;
    [container addSubview:lbl];
    return lbl;
}

- (UILabel *)rowLabelInView:(UIView *)container text:(NSString *)text tag:(NSInteger)tag {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = text;
    lbl.font = [UIFont systemFontOfSize:14.0];
    lbl.tag = tag;
    [container addSubview:lbl];
    return lbl;
}

#pragma mark - Build Display Controls

- (void)buildDisplayControls {
    UIView *c = self.displayContainer;

    /* Brightness */
    [self sectionLabelInView:c text:@"BRIGHTNESS" tag:100];
    self.brightnessValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.brightnessValueLabel.font = [UIFont systemFontOfSize:12.5];
    self.brightnessValueLabel.textAlignment = NSTextAlignmentRight;
    self.brightnessValueLabel.tag = 200;
    [c addSubview:self.brightnessValueLabel];

    self.brightLowIcon = [[UIImageView alloc] initWithImage:k93_settingsSunIcon(15.0)];
    self.brightLowIcon.contentMode = UIViewContentModeCenter;
    [c addSubview:self.brightLowIcon];

    self.brightHighIcon = [[UIImageView alloc] initWithImage:k93_settingsSunIcon(21.0)];
    self.brightHighIcon.contentMode = UIViewContentModeCenter;
    [c addSubview:self.brightHighIcon];

    self.brightnessSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.brightnessSlider.minimumValue = 0.02f;
    self.brightnessSlider.maximumValue = 1.0f;
    self.brightnessSlider.value = (float)[UIScreen mainScreen].brightness;
    [self.brightnessSlider addTarget:self action:@selector(brightnessChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.brightnessSlider];

    /* Theme Swatches */
    [self sectionLabelInView:c text:@"THEME" tag:101];
    NSArray<K93Theme *> *themes = [K93Theme allThemes];
    for (K93Theme *t in themes) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = (NSInteger)t.mode;
        [btn setTitle:t.displayName forState:UIControlStateNormal];
        [btn setTitleColor:t.textColor forState:UIControlStateNormal];
        btn.backgroundColor = t.backgroundColor;
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
        btn.layer.cornerRadius = 10.0;
        btn.layer.borderWidth = 1.5;
        [btn addTarget:self action:@selector(themeTapped:) forControlEvents:UIControlEventTouchUpInside];
        [c addSubview:btn];
        [self.themeButtons addObject:btn];
    }

    if (self.mode == K93SettingsPanelModeText) {
        /* Font Size A- / A+ stepper pill + slider */
        [self sectionLabelInView:c text:@"TEXT SIZE" tag:102];
        self.fontSizePill = [[UIView alloc] initWithFrame:CGRectZero];
        self.fontSizePill.layer.cornerRadius = 9.0;
        self.fontSizePill.layer.borderWidth = 0.75;
        self.fontSizePill.clipsToBounds = YES;
        [c addSubview:self.fontSizePill];

        self.fontDecButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [self.fontDecButton setTitle:@"A−" forState:UIControlStateNormal];
        self.fontDecButton.titleLabel.font = [UIFont boldSystemFontOfSize:14.0];
        [self.fontDecButton addTarget:self action:@selector(fontSizeDecrement) forControlEvents:UIControlEventTouchUpInside];
        [self.fontSizePill addSubview:self.fontDecButton];

        self.fontSizeValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.fontSizeValueLabel.font = [UIFont boldSystemFontOfSize:13.5];
        self.fontSizeValueLabel.textAlignment = NSTextAlignmentCenter;
        [self.fontSizePill addSubview:self.fontSizeValueLabel];

        self.fontIncButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [self.fontIncButton setTitle:@"A+" forState:UIControlStateNormal];
        self.fontIncButton.titleLabel.font = [UIFont boldSystemFontOfSize:17.5];
        [self.fontIncButton addTarget:self action:@selector(fontSizeIncrement) forControlEvents:UIControlEventTouchUpInside];
        [self.fontSizePill addSubview:self.fontIncButton];

        self.fontSizeSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.fontSizeSlider.minimumValue = 12.0f;
        self.fontSizeSlider.maximumValue = 34.0f;
        self.fontSizeSlider.value = (float)self.settings.fontSize;
        [self.fontSizeSlider addTarget:self action:@selector(fontSizeSliderChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.fontSizeSlider];

        /* Font Family picker */
        [self sectionLabelInView:c text:@"TYPEFACE" tag:103];
        for (NSUInteger i = 0; i < self.fontFamilies.count; i++) {
            NSString *fam = self.fontFamilies[i];
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.tag = (NSInteger)i;
            [btn setTitle:fam forState:UIControlStateNormal];
            UIFont *preview = [UIFont fontWithName:fam size:13.5] ?: [UIFont systemFontOfSize:13.5];
            btn.titleLabel.font = preview;
            btn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
            btn.layer.cornerRadius = 8.0;
            btn.layer.borderWidth = 1.0;
            [btn addTarget:self action:@selector(fontTapped:) forControlEvents:UIControlEventTouchUpInside];
            [c addSubview:btn];
            [self.fontButtons addObject:btn];
        }

        /* Line Height */
        [self sectionLabelInView:c text:@"LINE SPACING" tag:104];
        self.lineHeightValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.lineHeightValueLabel.font = [UIFont systemFontOfSize:12.5];
        self.lineHeightValueLabel.textAlignment = NSTextAlignmentRight;
        self.lineHeightValueLabel.tag = 204;
        [c addSubview:self.lineHeightValueLabel];

        self.lineHeightSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.lineHeightSlider.minimumValue = 1.1f;
        self.lineHeightSlider.maximumValue = 1.8f;
        self.lineHeightSlider.value = (float)self.settings.lineHeight;
        [self.lineHeightSlider addTarget:self action:@selector(lineHeightChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.lineHeightSlider];

        /* Margins */
        [self sectionLabelInView:c text:@"PAGE MARGINS" tag:105];
        self.marginValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.marginValueLabel.font = [UIFont systemFontOfSize:12.5];
        self.marginValueLabel.textAlignment = NSTextAlignmentRight;
        self.marginValueLabel.tag = 205;
        [c addSubview:self.marginValueLabel];

        self.marginSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.marginSlider.minimumValue = 16.0f;
        self.marginSlider.maximumValue = 96.0f;
        self.marginSlider.value = (float)self.settings.marginHorizontal;
        [self.marginSlider addTarget:self action:@selector(marginChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.marginSlider];

        /* Text Alignment */
        [self sectionLabelInView:c text:@"TEXT ALIGNMENT" tag:106];
        self.displayAlignmentControl = [[UISegmentedControl alloc] initWithItems:@[@"Left", @"Justified"]];
        self.displayAlignmentControl.selectedSegmentIndex = (self.settings.textAlignment == K93TextAlignmentJustified) ? 1 : 0;
        [self.displayAlignmentControl addTarget:self action:@selector(alignmentChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.displayAlignmentControl];
    }

    [self refreshValueLabels];
}

#pragma mark - Build Layout Controls

- (void)buildLayoutControls {
    UIView *c = self.layoutContainer;

    if (self.mode == K93SettingsPanelModePDF) {
        [self sectionLabelInView:c text:@"PAGE FIT & SMART CROP" tag:120];
        NSArray<NSString *> *titles = @[@"Fit Page", @"Fit Width", @"Smart Auto-Crop", @"Odd / Even Crop"];
        NSInteger modeValues[4] = {
            K93PDFCropModeFitPage,
            K93PDFCropModeFitWidth,
            K93PDFCropModeAutoCrop,
            K93PDFCropModeAutoCropOddEven
        };
        for (NSUInteger i = 0; i < titles.count; i++) {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.tag = modeValues[i];
            [btn setTitle:titles[i] forState:UIControlStateNormal];
            btn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
            btn.layer.cornerRadius = 9.0;
            btn.layer.borderWidth = 1.0;
            [btn addTarget:self action:@selector(pdfCropButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
            [c addSubview:btn];
            [self.pdfCropButtons addObject:btn];
        }

        [self rowLabelInView:c text:@"2-Column Reading Mode" tag:221];
        self.pdfTwoColumnSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
        self.pdfTwoColumnSwitch.on = self.settings.twoPageSpread;
        [self.pdfTwoColumnSwitch addTarget:self action:@selector(spreadChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.pdfTwoColumnSwitch];
    } else if (self.mode == K93SettingsPanelModeCBZ) {
        [self sectionLabelInView:c text:@"READING DIRECTION" tag:122];
        self.directionControl = [[UISegmentedControl alloc] initWithItems:@[@"Left to Right", @"Manga (RTL)"]];
        self.directionControl.selectedSegmentIndex = (self.settings.readingDirection == K93ReadingDirectionRTL) ? 1 : 0;
        [self.directionControl addTarget:self action:@selector(directionChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.directionControl];

        [self rowLabelInView:c text:@"Landscape 2-Page Spread" tag:223];
        self.spreadSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
        self.spreadSwitch.on = self.settings.twoPageSpread;
        [self.spreadSwitch addTarget:self action:@selector(spreadChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.spreadSwitch];

        [self rowLabelInView:c text:@"Auto-Crop Comic Margins" tag:224];
        self.cbzAutoCropSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
        self.cbzAutoCropSwitch.on = (self.settings.pdfCropMode == K93PDFCropModeAutoCrop);
        [self.cbzAutoCropSwitch addTarget:self action:@selector(cbzAutoCropChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.cbzAutoCropSwitch];
    } else {
        [self sectionLabelInView:c text:@"TEXT ALIGNMENT" tag:125];
        self.layoutAlignmentControl = [[UISegmentedControl alloc] initWithItems:@[@"Left", @"Justified"]];
        self.layoutAlignmentControl.selectedSegmentIndex = (self.settings.textAlignment == K93TextAlignmentJustified) ? 1 : 0;
        [self.layoutAlignmentControl addTarget:self action:@selector(alignmentChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.layoutAlignmentControl];
    }

    [self sectionLabelInView:c text:@"CHROME & FOOTER" tag:126];

    [self rowLabelInView:c text:@"Show Slim Page Footer" tag:227];
    self.footerSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    self.footerSwitch.on = self.settings.showFooter;
    [self.footerSwitch addTarget:self action:@selector(footerChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.footerSwitch];

    [self rowLabelInView:c text:@"Reading Progress Bar" tag:228];
    self.progressBarSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    self.progressBarSwitch.on = self.showProgressBar;
    [self.progressBarSwitch addTarget:self action:@selector(progressBarChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.progressBarSwitch];
}

#pragma mark - Layout

- (CGFloat)layoutDisplayControlsForWidth:(CGFloat)w {
    CGFloat pad = 16.0;
    CGFloat innerW = MAX(180.0, w - pad * 2.0);
    CGFloat y = 14.0;
    UIView *c = self.displayContainer;

    /* Brightness */
    [c viewWithTag:100].frame = CGRectMake(pad, y, innerW * 0.65, 16.0);
    self.brightnessValueLabel.frame = CGRectMake(pad + innerW * 0.65, y, innerW * 0.35, 16.0);
    y += 20.0;

    self.brightLowIcon.frame = CGRectMake(pad, y + 6.0, 20.0, 20.0);
    self.brightHighIcon.frame = CGRectMake(pad + innerW - 22.0, y + 5.0, 22.0, 22.0);
    self.brightnessSlider.frame = CGRectMake(pad + 28.0, y, innerW - 58.0, 32.0);
    y += 42.0;

    /* Theme Swatches */
    [c viewWithTag:101].frame = CGRectMake(pad, y, innerW, 16.0);
    y += 22.0;

    CGFloat gap = 8.0;
    CGFloat tBtnW = floor((innerW - gap * 3.0) / 4.0);
    for (NSUInteger i = 0; i < self.themeButtons.count; i++) {
        self.themeButtons[i].frame = CGRectMake(pad + (CGFloat)i * (tBtnW + gap), y, tBtnW, 38.0);
    }
    y += 50.0;

    if (self.mode == K93SettingsPanelModeText) {
        /* Text size */
        [c viewWithTag:102].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 22.0;

        self.fontSizePill.frame = CGRectMake(pad, y, innerW, 36.0);
        CGFloat segW = floor(innerW / 3.0);
        self.fontDecButton.frame = CGRectMake(0.0, 0.0, segW, 36.0);
        self.fontSizeValueLabel.frame = CGRectMake(segW, 0.0, innerW - segW * 2.0, 36.0);
        self.fontIncButton.frame = CGRectMake(innerW - segW, 0.0, segW, 36.0);
        y += 42.0;

        self.fontSizeSlider.frame = CGRectMake(pad, y, innerW, 30.0);
        y += 40.0;

        /* Typeface */
        [c viewWithTag:103].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 22.0;

        NSInteger cols = (innerW >= 380.0) ? 3 : 2;
        CGFloat fBtnW = floor((innerW - gap * (CGFloat)(cols - 1)) / (CGFloat)cols);
        for (NSUInteger i = 0; i < self.fontButtons.count; i++) {
            NSInteger row = (NSInteger)i / cols;
            NSInteger col = (NSInteger)i % cols;
            self.fontButtons[i].frame = CGRectMake(pad + (CGFloat)col * (fBtnW + gap),
                                                   y + (CGFloat)row * 40.0,
                                                   fBtnW, 34.0);
        }
        NSInteger fontRows = ((NSInteger)self.fontButtons.count + cols - 1) / cols;
        y += (CGFloat)fontRows * 40.0 + 10.0;

        /* Line height */
        [c viewWithTag:104].frame = CGRectMake(pad, y, innerW * 0.65, 16.0);
        self.lineHeightValueLabel.frame = CGRectMake(pad + innerW * 0.65, y, innerW * 0.35, 16.0);
        y += 20.0;
        self.lineHeightSlider.frame = CGRectMake(pad, y, innerW, 30.0);
        y += 38.0;

        /* Margins */
        [c viewWithTag:105].frame = CGRectMake(pad, y, innerW * 0.65, 16.0);
        self.marginValueLabel.frame = CGRectMake(pad + innerW * 0.65, y, innerW * 0.35, 16.0);
        y += 20.0;
        self.marginSlider.frame = CGRectMake(pad, y, innerW, 30.0);
        y += 38.0;

        /* Alignment */
        [c viewWithTag:106].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 22.0;
        self.displayAlignmentControl.frame = CGRectMake(pad, y, innerW, 32.0);
        y += 46.0;
    }

    c.frame = CGRectMake(0.0, 0.0, w, y);
    return y;
}

- (CGFloat)layoutLayoutControlsForWidth:(CGFloat)w {
    CGFloat pad = 16.0;
    CGFloat innerW = MAX(180.0, w - pad * 2.0);
    CGFloat y = 14.0;
    CGFloat gap = 8.0;
    UIView *c = self.layoutContainer;

    if (self.mode == K93SettingsPanelModePDF) {
        [c viewWithTag:120].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 22.0;

        CGFloat halfW = floor((innerW - gap) * 0.5);
        for (NSUInteger i = 0; i < self.pdfCropButtons.count; i++) {
            NSInteger row = (NSInteger)(i / 2);
            NSInteger col = (NSInteger)(i % 2);
            self.pdfCropButtons[i].frame = CGRectMake(pad + (CGFloat)col * (halfW + gap),
                                                      y + (CGFloat)row * 44.0,
                                                      halfW, 36.0);
        }
        y += 96.0;

        [c viewWithTag:221].frame = CGRectMake(pad, y + 4.0, innerW - 64.0, 24.0);
        self.pdfTwoColumnSwitch.frame = CGRectMake(pad + innerW - 51.0, y, 51.0, 31.0);
        y += 46.0;
    } else if (self.mode == K93SettingsPanelModeCBZ) {
        [c viewWithTag:122].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 22.0;
        self.directionControl.frame = CGRectMake(pad, y, innerW, 32.0);
        y += 46.0;

        [c viewWithTag:223].frame = CGRectMake(pad, y + 4.0, innerW - 64.0, 24.0);
        self.spreadSwitch.frame = CGRectMake(pad + innerW - 51.0, y, 51.0, 31.0);
        y += 44.0;

        [c viewWithTag:224].frame = CGRectMake(pad, y + 4.0, innerW - 64.0, 24.0);
        self.cbzAutoCropSwitch.frame = CGRectMake(pad + innerW - 51.0, y, 51.0, 31.0);
        y += 46.0;
    } else {
        [c viewWithTag:125].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 22.0;
        self.layoutAlignmentControl.frame = CGRectMake(pad, y, innerW, 32.0);
        y += 48.0;
    }

    [c viewWithTag:126].frame = CGRectMake(pad, y, innerW, 16.0);
    y += 24.0;

    [c viewWithTag:227].frame = CGRectMake(pad, y + 4.0, innerW - 64.0, 24.0);
    self.footerSwitch.frame = CGRectMake(pad + innerW - 51.0, y, 51.0, 31.0);
    y += 44.0;

    [c viewWithTag:228].frame = CGRectMake(pad, y + 4.0, innerW - 64.0, 24.0);
    self.progressBarSwitch.frame = CGRectMake(pad + innerW - 51.0, y, 51.0, 31.0);
    y += 48.0;

    c.frame = CGRectMake(0.0, 0.0, w, y);
    return y;
}

- (void)layoutCardAndControls {
    CGRect bounds = self.view.bounds;
    CGFloat bw = CGRectGetWidth(bounds);
    CGFloat bh = CGRectGetHeight(bounds);
    CGFloat headerH = 48.0;

    if (self.floatingPresentation) {
        self.dimBackdropView.frame = bounds;
        CGFloat cardW = MIN(364.0, bw - 24.0);
        CGFloat displayH = [self layoutDisplayControlsForWidth:cardW];
        CGFloat layoutH = [self layoutLayoutControlsForWidth:cardW];
        CGFloat activeH = (self.tabSegmentControl.selectedSegmentIndex == 0) ? displayH : layoutH;

        CGFloat topY = (CGRectGetMaxY(self.anchorRect) > 10.0)
            ? (CGRectGetMaxY(self.anchorRect) + 8.0)
            : 74.0;
        topY = MAX(28.0, MIN(topY, bh - 220.0));
        CGFloat maxCardH = MAX(200.0, bh - topY - 24.0);
        CGFloat cardH = MIN(headerH + activeH, maxCardH);

        CGFloat cardX = bw - self.anchorRightInset - cardW;
        cardX = MAX(12.0, MIN(cardX, bw - cardW - 12.0));

        self.cardShadowView.frame = CGRectMake(cardX, topY, cardW, cardH);
        self.cardShadowView.layer.shadowPath =
            [UIBezierPath bezierPathWithRoundedRect:self.cardShadowView.bounds cornerRadius:14.0].CGPath;
        self.cardContainerView.frame = self.cardShadowView.bounds;
        self.cardBlurView.frame = self.cardContainerView.bounds;
        self.cardTintView.frame = self.cardContainerView.bounds;

        self.tabHeaderView.frame = CGRectMake(0.0, 0.0, cardW, headerH);
        self.tabSegmentControl.frame = CGRectMake(16.0, 9.0, cardW - 32.0, 30.0);
        self.tabDivider.frame = CGRectMake(0.0, headerH - 0.5, cardW, 0.5);

        self.scrollView.frame = CGRectMake(0.0, headerH, cardW, MAX(40.0, cardH - headerH));
        self.scrollView.contentSize = CGSizeMake(cardW, activeH);
    } else {
        CGFloat topY = self.topLayoutGuide.length;
        self.tabHeaderView.frame = CGRectMake(0.0, topY, bw, headerH);
        self.tabSegmentControl.frame = CGRectMake(20.0, 9.0, bw - 40.0, 30.0);
        self.tabDivider.frame = CGRectMake(0.0, headerH - 0.5, bw, 0.5);

        CGFloat displayH = [self layoutDisplayControlsForWidth:bw];
        CGFloat layoutH = [self layoutLayoutControlsForWidth:bw];
        CGFloat activeH = (self.tabSegmentControl.selectedSegmentIndex == 0) ? displayH : layoutH;

        self.scrollView.frame = CGRectMake(0.0, topY + headerH, bw, MAX(40.0, bh - topY - headerH));
        self.scrollView.contentSize = CGSizeMake(bw, activeH);
    }
}

#pragma mark - Theme Styling

- (void)rebuildCardBlurForTheme:(K93Theme *)theme {
    if (!self.floatingPresentation) return;
    BOOL useBlur = (!UIAccessibilityIsReduceTransparencyEnabled() &&
                    theme.mode != K93ThemeModeEInk &&
                    [UIVisualEffectView class] != nil &&
                    [UIBlurEffect class] != nil);
    if (!useBlur) {
        self.cardBlurView.hidden = YES;
        self.cardContainerView.backgroundColor = theme.surfaceColor;
        self.cardTintView.backgroundColor = [UIColor clearColor];
        return;
    }

    if (!self.cardBlurView || self.activeBlurStyle != theme.blurEffectStyle) {
        [self.cardBlurView removeFromSuperview];
        UIBlurEffect *effect = [UIBlurEffect effectWithStyle:theme.blurEffectStyle];
        self.cardBlurView = [[UIVisualEffectView alloc] initWithEffect:effect];
        self.cardBlurView.userInteractionEnabled = NO;
        self.cardBlurView.frame = self.cardContainerView.bounds;
        [self.cardContainerView insertSubview:self.cardBlurView atIndex:0];
        self.activeBlurStyle = theme.blurEffectStyle;
    }

    self.cardBlurView.hidden = NO;
    self.cardContainerView.backgroundColor = [UIColor clearColor];
    CGFloat alpha = theme.isDark ? 0.62 : (theme.mode == K93ThemeModeSepia ? 0.68 : 0.58);
    self.cardTintView.backgroundColor = [theme.surfaceColor colorWithAlphaComponent:alpha];
}

- (void)applyLabelColorsInContainer:(UIView *)container theme:(K93Theme *)theme {
    for (UIView *sub in container.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            lbl.textColor = (lbl.tag >= 100 && lbl.tag < 200) ? theme.secondaryTextColor : theme.textColor;
        }
    }
}

- (void)applyCurrentThemeColors {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    if (self.floatingPresentation) {
        [self rebuildCardBlurForTheme:theme];
        self.cardContainerView.layer.borderColor = theme.borderColor.CGColor;
        self.scrollView.backgroundColor = [UIColor clearColor];
        self.tabHeaderView.backgroundColor = [UIColor clearColor];
    } else {
        self.view.backgroundColor = theme.surfaceColor;
        self.scrollView.backgroundColor = theme.surfaceColor;
        self.tabHeaderView.backgroundColor = theme.surfaceColor;
    }

    self.tabDivider.backgroundColor = theme.borderColor;
    self.tabSegmentControl.tintColor = theme.accentColor;

    [self applyLabelColorsInContainer:self.displayContainer theme:theme];
    [self applyLabelColorsInContainer:self.layoutContainer theme:theme];

    self.brightLowIcon.tintColor = theme.secondaryTextColor;
    self.brightHighIcon.tintColor = theme.textColor;
    self.brightnessSlider.minimumTrackTintColor = theme.accentColor;
    self.brightnessSlider.maximumTrackTintColor = theme.borderColor;

    for (UIButton *btn in self.themeButtons) {
        BOOL sel = (btn.tag == (NSInteger)self.settings.themeMode);
        btn.layer.borderWidth = sel ? 2.5 : 1.0;
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.borderColor.CGColor;
    }

    self.fontSizePill.backgroundColor = theme.backgroundColor;
    self.fontSizePill.layer.borderColor = theme.borderColor.CGColor;
    [self.fontDecButton setTitleColor:theme.textColor forState:UIControlStateNormal];
    [self.fontIncButton setTitleColor:theme.textColor forState:UIControlStateNormal];
    self.fontSizeValueLabel.textColor = theme.accentColor;

    for (NSUInteger i = 0; i < self.fontButtons.count; i++) {
        UIButton *btn = self.fontButtons[i];
        BOOL sel = [self.fontFamilies[i] isEqualToString:self.settings.fontFamily];
        btn.backgroundColor = sel ? theme.accentColor : theme.backgroundColor;
        [btn setTitleColor:(sel ? [UIColor whiteColor] : theme.textColor) forState:UIControlStateNormal];
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.borderColor.CGColor;
    }

    for (UIButton *btn in self.pdfCropButtons) {
        BOOL sel = (btn.tag == (NSInteger)self.settings.pdfCropMode);
        btn.backgroundColor = sel ? theme.accentColor : theme.backgroundColor;
        [btn setTitleColor:(sel ? [UIColor whiteColor] : theme.textColor) forState:UIControlStateNormal];
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.borderColor.CGColor;
    }

    self.fontSizeSlider.minimumTrackTintColor = theme.accentColor;
    self.lineHeightSlider.minimumTrackTintColor = theme.accentColor;
    self.marginSlider.minimumTrackTintColor = theme.accentColor;
    self.displayAlignmentControl.tintColor = theme.accentColor;
    self.layoutAlignmentControl.tintColor = theme.accentColor;
    self.directionControl.tintColor = theme.accentColor;
    self.pdfTwoColumnSwitch.onTintColor = theme.accentColor;
    self.spreadSwitch.onTintColor = theme.accentColor;
    self.cbzAutoCropSwitch.onTintColor = theme.accentColor;
    self.footerSwitch.onTintColor = theme.accentColor;
    self.progressBarSwitch.onTintColor = theme.accentColor;
}

- (void)refreshValueLabels {
    self.brightnessValueLabel.text = [NSString stringWithFormat:@"%d%%", (int)roundf(self.brightnessSlider.value * 100.0f)];
    self.fontSizeValueLabel.text = [NSString stringWithFormat:@"%.0f pt", self.settings.fontSize];
    self.lineHeightValueLabel.text = [NSString stringWithFormat:@"%.2fx", self.settings.lineHeight];
    self.marginValueLabel.text = [NSString stringWithFormat:@"%.0f pt", self.settings.marginHorizontal];
}

- (void)notifyChanged {
    if (self.onSettingsChanged) {
        self.onSettingsChanged([self.settings copy]);
    }
}

#pragma mark - Control Actions

- (void)tabChanged:(UISegmentedControl *)sender {
    BOOL showDisplay = (sender.selectedSegmentIndex == 0);
    self.displayContainer.hidden = !showDisplay;
    self.layoutContainer.hidden = showDisplay;
    self.scrollView.contentOffset = CGPointZero;
    [UIView animateWithDuration:0.18 animations:^{
        [self layoutCardAndControls];
    }];
}

- (void)brightnessChanged:(UISlider *)sender {
    [UIScreen mainScreen].brightness = sender.value;
    [self refreshValueLabels];
}

- (void)themeTapped:(UIButton *)sender {
    self.settings.themeMode = (K93ThemeMode)sender.tag;
    [K93Theme setSavedGlobalThemeMode:self.settings.themeMode];
    [self applyCurrentThemeColors];
    [self notifyChanged];
}

- (void)fontTapped:(UIButton *)sender {
    NSUInteger idx = (NSUInteger)sender.tag;
    if (idx < self.fontFamilies.count) {
        self.settings.fontFamily = self.fontFamilies[idx];
        [self applyCurrentThemeColors];
        [self notifyChanged];
    }
}

- (void)fontSizeDecrement {
    CGFloat sz = MAX(12.0, self.settings.fontSize - 1.0);
    self.settings.fontSize = sz;
    self.fontSizeSlider.value = (float)sz;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)fontSizeIncrement {
    CGFloat sz = MIN(34.0, self.settings.fontSize + 1.0);
    self.settings.fontSize = sz;
    self.fontSizeSlider.value = (float)sz;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)fontSizeSliderChanged:(UISlider *)sender {
    CGFloat sz = roundf(sender.value);
    self.settings.fontSize = sz;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)lineHeightChanged:(UISlider *)sender {
    CGFloat lh = roundf(sender.value * 20.0f) / 20.0f;
    self.settings.lineHeight = lh;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)marginChanged:(UISlider *)sender {
    CGFloat m = roundf(sender.value / 4.0f) * 4.0f;
    self.settings.marginHorizontal = m;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)alignmentChanged:(UISegmentedControl *)sender {
    self.settings.textAlignment = (sender.selectedSegmentIndex == 1) ? K93TextAlignmentJustified : K93TextAlignmentLeft;
    self.displayAlignmentControl.selectedSegmentIndex = sender.selectedSegmentIndex;
    self.layoutAlignmentControl.selectedSegmentIndex = sender.selectedSegmentIndex;
    [self notifyChanged];
}

- (void)pdfCropButtonTapped:(UIButton *)sender {
    self.settings.pdfCropMode = (K93PDFCropMode)sender.tag;
    [self applyCurrentThemeColors];
    [self notifyChanged];
}

- (void)directionChanged:(UISegmentedControl *)sender {
    self.settings.readingDirection = (sender.selectedSegmentIndex == 1) ? K93ReadingDirectionRTL : K93ReadingDirectionLTR;
    [self notifyChanged];
}

- (void)spreadChanged:(UISwitch *)sender {
    self.settings.twoPageSpread = sender.isOn;
    [self notifyChanged];
}

- (void)cbzAutoCropChanged:(UISwitch *)sender {
    self.settings.pdfCropMode = sender.isOn ? K93PDFCropModeAutoCrop : K93PDFCropModeNone;
    [self notifyChanged];
}

- (void)footerChanged:(UISwitch *)sender {
    self.settings.showFooter = sender.isOn;
    [self notifyChanged];
}

- (void)progressBarChanged:(UISwitch *)sender {
    self.showProgressBar = sender.isOn;
    if (self.onProgressBarChanged) {
        self.onProgressBarChanged(sender.isOn);
    }
}

@end
