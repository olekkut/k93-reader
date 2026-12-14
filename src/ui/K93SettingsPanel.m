#import "K93SettingsPanel.h"
#import "K93Theme.h"
#import "K93CoreTextPaginator.h"

@interface K93SettingsPanel ()
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, assign) K93SettingsPanelMode mode;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) NSMutableArray<UIButton *> *themeButtons;
@property (nonatomic, strong) NSMutableArray<UIButton *> *fontButtons;
@property (nonatomic, strong) NSArray<NSString *> *fontFamilies;

@property (nonatomic, strong) UILabel *fontSizeValueLabel;
@property (nonatomic, strong) UISlider *fontSizeSlider;
@property (nonatomic, strong) UIStepper *fontSizeStepper;

@property (nonatomic, strong) UILabel *lineHeightValueLabel;
@property (nonatomic, strong) UISlider *lineHeightSlider;

@property (nonatomic, strong) UILabel *marginValueLabel;
@property (nonatomic, strong) UISlider *marginSlider;

@property (nonatomic, strong) UISegmentedControl *alignmentControl;
@property (nonatomic, strong) UISegmentedControl *pdfCropControl;
@property (nonatomic, strong) UISegmentedControl *directionControl;
@property (nonatomic, strong) UISwitch *spreadSwitch;
@property (nonatomic, strong) UISwitch *cbzAutoCropSwitch;
@property (nonatomic, strong) UISwitch *footerSwitch;
@end

@implementation K93SettingsPanel

- (instancetype)initWithSettings:(K93BookSettings *)settings mode:(K93SettingsPanelMode)mode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _settings = [settings copy];
        _mode = mode;
        _themeButtons = [NSMutableArray array];
        _fontButtons = [NSMutableArray array];
        _fontFamilies = [K93TextLayoutConfig availableFontFamilies];
        self.title = @"Reading Settings";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(closePanel)];

    self.scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.scrollView];

    [self buildControls];
    [self applyCurrentThemeColors];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutControls];
}

- (void)closePanel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (UILabel *)sectionLabelWithText:(NSString *)text tag:(NSInteger)tag {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = text;
    lbl.font = [UIFont boldSystemFontOfSize:13.0];
    lbl.tag = tag;
    [self.scrollView addSubview:lbl];
    return lbl;
}

- (void)buildControls {
    /* Theme section */
    [self sectionLabelWithText:@"THEME" tag:100];
    NSArray<K93Theme *> *themes = [K93Theme allThemes];
    for (NSUInteger i = 0; i < themes.count; i++) {
        K93Theme *t = themes[i];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = (NSInteger)t.mode;
        [btn setTitle:t.displayName forState:UIControlStateNormal];
        [btn setTitleColor:t.textColor forState:UIControlStateNormal];
        btn.backgroundColor = t.backgroundColor;
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:14.0];
        btn.layer.cornerRadius = 8.0;
        btn.layer.borderWidth = 1.5;
        [btn addTarget:self action:@selector(themeTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.scrollView addSubview:btn];
        [self.themeButtons addObject:btn];
    }

    if (self.mode == K93SettingsPanelModeText) {
        [self sectionLabelWithText:@"FONT FAMILY" tag:101];
        for (NSUInteger i = 0; i < self.fontFamilies.count; i++) {
            NSString *fam = self.fontFamilies[i];
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.tag = (NSInteger)i;
            [btn setTitle:fam forState:UIControlStateNormal];
            UIFont *preview = [UIFont fontWithName:fam size:14.0] ?: [UIFont systemFontOfSize:14.0];
            btn.titleLabel.font = preview;
            btn.layer.cornerRadius = 7.0;
            btn.layer.borderWidth = 1.0;
            [btn addTarget:self action:@selector(fontTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.scrollView addSubview:btn];
            [self.fontButtons addObject:btn];
        }

        [self sectionLabelWithText:@"FONT SIZE" tag:102];
        self.fontSizeValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.fontSizeValueLabel.font = [UIFont systemFontOfSize:14.0];
        self.fontSizeValueLabel.textAlignment = NSTextAlignmentRight;
        [self.scrollView addSubview:self.fontSizeValueLabel];

        self.fontSizeSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.fontSizeSlider.minimumValue = 12.0f;
        self.fontSizeSlider.maximumValue = 34.0f;
        self.fontSizeSlider.value = (float)self.settings.fontSize;
        [self.fontSizeSlider addTarget:self action:@selector(fontSizeSliderChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.fontSizeSlider];

        self.fontSizeStepper = [[UIStepper alloc] initWithFrame:CGRectZero];
        self.fontSizeStepper.minimumValue = 12.0;
        self.fontSizeStepper.maximumValue = 34.0;
        self.fontSizeStepper.stepValue = 1.0;
        self.fontSizeStepper.value = (double)self.settings.fontSize;
        [self.fontSizeStepper addTarget:self action:@selector(fontSizeStepperChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.fontSizeStepper];

        [self sectionLabelWithText:@"LINE HEIGHT" tag:103];
        self.lineHeightValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.lineHeightValueLabel.font = [UIFont systemFontOfSize:14.0];
        self.lineHeightValueLabel.textAlignment = NSTextAlignmentRight;
        [self.scrollView addSubview:self.lineHeightValueLabel];

        self.lineHeightSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.lineHeightSlider.minimumValue = 1.1f;
        self.lineHeightSlider.maximumValue = 1.8f;
        self.lineHeightSlider.value = (float)self.settings.lineHeight;
        [self.lineHeightSlider addTarget:self action:@selector(lineHeightChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.lineHeightSlider];

        [self sectionLabelWithText:@"MARGINS" tag:104];
        self.marginValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.marginValueLabel.font = [UIFont systemFontOfSize:14.0];
        self.marginValueLabel.textAlignment = NSTextAlignmentRight;
        [self.scrollView addSubview:self.marginValueLabel];

        self.marginSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.marginSlider.minimumValue = 16.0f;
        self.marginSlider.maximumValue = 96.0f;
        self.marginSlider.value = (float)self.settings.marginHorizontal;
        [self.marginSlider addTarget:self action:@selector(marginChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.marginSlider];

        [self sectionLabelWithText:@"ALIGNMENT" tag:105];
        self.alignmentControl = [[UISegmentedControl alloc] initWithItems:@[@"Left", @"Justified"]];
        self.alignmentControl.selectedSegmentIndex = (self.settings.textAlignment == K93TextAlignmentJustified) ? 1 : 0;
        [self.alignmentControl addTarget:self action:@selector(alignmentChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.alignmentControl];
    } else if (self.mode == K93SettingsPanelModePDF) {
        [self sectionLabelWithText:@"PDF FIT & AUTO-CROP MODE" tag:106];
        self.pdfCropControl = [[UISegmentedControl alloc] initWithItems:@[@"Fit Width", @"Fit Page", @"Auto-Crop", @"Odd/Even"]];
        NSInteger seg = 2;
        switch (self.settings.pdfCropMode) {
            case K93PDFCropModeFitWidth:        seg = 0; break;
            case K93PDFCropModeFitPage:         seg = 1; break;
            case K93PDFCropModeAutoCrop:        seg = 2; break;
            case K93PDFCropModeAutoCropOddEven: seg = 3; break;
            default:                            seg = 1; break;
        }
        self.pdfCropControl.selectedSegmentIndex = seg;
        [self.pdfCropControl addTarget:self action:@selector(pdfCropChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.pdfCropControl];
    } else if (self.mode == K93SettingsPanelModeCBZ) {
        [self sectionLabelWithText:@"READING DIRECTION" tag:107];
        self.directionControl = [[UISegmentedControl alloc] initWithItems:@[@"Left to Right", @"Manga (RTL)"]];
        self.directionControl.selectedSegmentIndex = (self.settings.readingDirection == K93ReadingDirectionRTL) ? 1 : 0;
        [self.directionControl addTarget:self action:@selector(directionChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.directionControl];

        [self sectionLabelWithText:@"LANDSCAPE 2-PAGE SPREAD" tag:108];
        self.spreadSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
        self.spreadSwitch.on = self.settings.twoPageSpread;
        [self.spreadSwitch addTarget:self action:@selector(spreadChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.spreadSwitch];

        [self sectionLabelWithText:@"AUTO-CROP COMIC MARGINS" tag:109];
        self.cbzAutoCropSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
        self.cbzAutoCropSwitch.on = (self.settings.pdfCropMode == K93PDFCropModeAutoCrop);
        [self.cbzAutoCropSwitch addTarget:self action:@selector(cbzAutoCropChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.cbzAutoCropSwitch];
    }

    [self sectionLabelWithText:@"SHOW SLIM FOOTER BAR" tag:110];
    self.footerSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    self.footerSwitch.on = self.settings.showFooter;
    [self.footerSwitch addTarget:self action:@selector(footerChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:self.footerSwitch];

    [self refreshValueLabels];
}

- (void)layoutControls {
    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat pad = 20.0;
    CGFloat innerW = MAX(200.0, w - pad * 2.0);
    CGFloat y = 18.0;

    /* Theme */
    UIView *themeLbl = [self.scrollView viewWithTag:100];
    themeLbl.frame = CGRectMake(pad, y, innerW, 20.0);
    y += 26.0;

    CGFloat gap = 10.0;
    CGFloat btnW = (innerW - gap * 3.0) / 4.0;
    for (NSUInteger i = 0; i < self.themeButtons.count; i++) {
        self.themeButtons[i].frame = CGRectMake(pad + i * (btnW + gap), y, btnW, 40.0);
    }
    y += 56.0;

    if (self.mode == K93SettingsPanelModeText) {
        UIView *fontLbl = [self.scrollView viewWithTag:101];
        fontLbl.frame = CGRectMake(pad, y, innerW, 20.0);
        y += 26.0;

        NSInteger cols = (innerW >= 420.0) ? 4 : 2;
        CGFloat fBtnW = (innerW - gap * (cols - 1)) / (CGFloat)cols;
        for (NSUInteger i = 0; i < self.fontButtons.count; i++) {
            NSInteger row = (NSInteger)i / cols;
            NSInteger col = (NSInteger)i % cols;
            self.fontButtons[i].frame = CGRectMake(pad + col * (fBtnW + gap),
                                                   y + row * 44.0,
                                                   fBtnW, 36.0);
        }
        NSInteger fontRows = ((NSInteger)self.fontButtons.count + cols - 1) / cols;
        y += fontRows * 44.0 + 12.0;

        UIView *fsLbl = [self.scrollView viewWithTag:102];
        fsLbl.frame = CGRectMake(pad, y, innerW * 0.6, 20.0);
        self.fontSizeValueLabel.frame = CGRectMake(pad + innerW * 0.6, y, innerW * 0.4, 20.0);
        y += 26.0;

        CGFloat stepW = 94.0;
        self.fontSizeSlider.frame = CGRectMake(pad, y, innerW - stepW - 12.0, 32.0);
        self.fontSizeStepper.frame = CGRectMake(pad + innerW - stepW, y + 1.0, stepW, 30.0);
        y += 48.0;

        UIView *lhLbl = [self.scrollView viewWithTag:103];
        lhLbl.frame = CGRectMake(pad, y, innerW * 0.6, 20.0);
        self.lineHeightValueLabel.frame = CGRectMake(pad + innerW * 0.6, y, innerW * 0.4, 20.0);
        y += 24.0;
        self.lineHeightSlider.frame = CGRectMake(pad, y, innerW, 32.0);
        y += 46.0;

        UIView *mLbl = [self.scrollView viewWithTag:104];
        mLbl.frame = CGRectMake(pad, y, innerW * 0.6, 20.0);
        self.marginValueLabel.frame = CGRectMake(pad + innerW * 0.6, y, innerW * 0.4, 20.0);
        y += 24.0;
        self.marginSlider.frame = CGRectMake(pad, y, innerW, 32.0);
        y += 46.0;

        UIView *alLbl = [self.scrollView viewWithTag:105];
        alLbl.frame = CGRectMake(pad, y, innerW, 20.0);
        y += 26.0;
        self.alignmentControl.frame = CGRectMake(pad, y, innerW, 34.0);
        y += 50.0;
    } else if (self.mode == K93SettingsPanelModePDF) {
        UIView *cropLbl = [self.scrollView viewWithTag:106];
        cropLbl.frame = CGRectMake(pad, y, innerW, 20.0);
        y += 26.0;
        self.pdfCropControl.frame = CGRectMake(pad, y, innerW, 36.0);
        y += 54.0;
    } else if (self.mode == K93SettingsPanelModeCBZ) {
        UIView *dirLbl = [self.scrollView viewWithTag:107];
        dirLbl.frame = CGRectMake(pad, y, innerW, 20.0);
        y += 26.0;
        self.directionControl.frame = CGRectMake(pad, y, innerW, 34.0);
        y += 52.0;

        UIView *spLbl = [self.scrollView viewWithTag:108];
        spLbl.frame = CGRectMake(pad, y + 5.0, innerW - 70.0, 22.0);
        self.spreadSwitch.frame = CGRectMake(pad + innerW - 51.0, y, 51.0, 31.0);
        y += 48.0;

        UIView *acLbl = [self.scrollView viewWithTag:109];
        acLbl.frame = CGRectMake(pad, y + 5.0, innerW - 70.0, 22.0);
        self.cbzAutoCropSwitch.frame = CGRectMake(pad + innerW - 51.0, y, 51.0, 31.0);
        y += 48.0;
    }

    UIView *ftLbl = [self.scrollView viewWithTag:110];
    ftLbl.frame = CGRectMake(pad, y + 5.0, innerW - 70.0, 22.0);
    self.footerSwitch.frame = CGRectMake(pad + innerW - 51.0, y, 51.0, 31.0);
    y += 56.0;

    self.scrollView.contentSize = CGSizeMake(w, y);
}

- (void)applyCurrentThemeColors {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.surfaceColor;
    self.scrollView.backgroundColor = theme.surfaceColor;

    for (UIView *sub in self.scrollView.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            lbl.textColor = (lbl.tag >= 100 && lbl.tag <= 120) ? theme.secondaryTextColor : theme.textColor;
        }
    }

    for (UIButton *btn in self.themeButtons) {
        BOOL sel = (btn.tag == (NSInteger)self.settings.themeMode);
        btn.layer.borderWidth = sel ? 2.5 : 1.0;
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.borderColor.CGColor;
    }

    for (NSUInteger i = 0; i < self.fontButtons.count; i++) {
        UIButton *btn = self.fontButtons[i];
        BOOL sel = [self.fontFamilies[i] isEqualToString:self.settings.fontFamily];
        btn.backgroundColor = sel ? theme.accentColor : theme.backgroundColor;
        [btn setTitleColor:(sel ? [UIColor whiteColor] : theme.textColor) forState:UIControlStateNormal];
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.borderColor.CGColor;
    }

    self.fontSizeSlider.tintColor = theme.accentColor;
    self.fontSizeStepper.tintColor = theme.accentColor;
    self.lineHeightSlider.tintColor = theme.accentColor;
    self.marginSlider.tintColor = theme.accentColor;
    self.alignmentControl.tintColor = theme.accentColor;
    self.pdfCropControl.tintColor = theme.accentColor;
    self.directionControl.tintColor = theme.accentColor;
}

- (void)refreshValueLabels {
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

- (void)themeTapped:(UIButton *)sender {
    self.settings.themeMode = (K93ThemeMode)sender.tag;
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

- (void)fontSizeSliderChanged:(UISlider *)sender {
    CGFloat sz = roundf(sender.value);
    self.settings.fontSize = sz;
    self.fontSizeStepper.value = (double)sz;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)fontSizeStepperChanged:(UIStepper *)sender {
    CGFloat sz = (CGFloat)sender.value;
    self.settings.fontSize = sz;
    self.fontSizeSlider.value = (float)sz;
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
    [self notifyChanged];
}

- (void)pdfCropChanged:(UISegmentedControl *)sender {
    switch (sender.selectedSegmentIndex) {
        case 0: self.settings.pdfCropMode = K93PDFCropModeFitWidth; break;
        case 1: self.settings.pdfCropMode = K93PDFCropModeFitPage; break;
        case 2: self.settings.pdfCropMode = K93PDFCropModeAutoCrop; break;
        case 3: self.settings.pdfCropMode = K93PDFCropModeAutoCropOddEven; break;
        default: break;
    }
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

@end
