#import "K93SettingsPanel.h"
#import "K93Theme.h"
#import "K93FontManager.h"
#import "K93ReaderChrome.h"
#import <math.h>

static const CGFloat kK93PopoverWidth  = 320.0;
static const CGFloat kK93PopoverHeight = 396.0;
static const CGFloat kK93MinTouchSize  = 44.0;

static CGFloat k93_settingsOnePixel(void) {
    CGFloat s = [UIScreen mainScreen].scale;
    return (s > 1.0) ? (1.0 / s) : 1.0;
}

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

/* UISwitch subclass whose hit area always expands to at least 44 x 44pt on iOS 8. */
@interface K93TouchTargetSwitch : UISwitch
@end

@implementation K93TouchTargetSwitch

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    CGFloat dx = MIN(0.0, (CGRectGetWidth(self.bounds) - kK93MinTouchSize) * 0.5);
    CGFloat dy = MIN(0.0, (CGRectGetHeight(self.bounds) - kK93MinTouchSize) * 0.5);
    CGRect expanded = CGRectInset(self.bounds, dx, dy);
    return CGRectContainsPoint(expanded, point);
}

@end

@interface K93SettingsPanel ()
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, assign) K93SettingsPanelMode mode;

@property (nonatomic, strong) UIView *tabHeaderView;
@property (nonatomic, strong) UISegmentedControl *tabSegmentControl;
@property (nonatomic, strong) UIView *tabDivider;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *typeContainer;
@property (nonatomic, strong) UIView *pageContainer;

/* Tab 1: Type / View controls */
@property (nonatomic, strong) UIImageView *brightLowIcon;
@property (nonatomic, strong) UIImageView *brightHighIcon;
@property (nonatomic, strong) UISlider *brightnessSlider;
@property (nonatomic, strong) UILabel *brightnessValueLabel;

@property (nonatomic, strong) NSMutableArray<UIButton *> *themeButtons;
@property (nonatomic, strong) NSMutableArray<UIButton *> *fontButtons;
@property (nonatomic, strong) NSArray<NSString *> *fontFamilies;
@property (nonatomic, assign) NSUInteger bundledFontCount;
@property (nonatomic, assign) NSUInteger customFontCount;

@property (nonatomic, strong) UIView *fontSizePill;
@property (nonatomic, strong) UIButton *fontDecButton;
@property (nonatomic, strong) UILabel *fontSizeValueLabel;
@property (nonatomic, strong) UIButton *fontIncButton;
@property (nonatomic, strong) UISlider *fontSizeSlider;

@property (nonatomic, strong) UILabel *lineHeightValueLabel;
@property (nonatomic, strong) UISlider *lineHeightSlider;

/* PDF/DjVu View tab scan enhancement controls */
@property (nonatomic, strong) UILabel *scanContrastValueLabel;
@property (nonatomic, strong) UISlider *scanContrastSlider;
@property (nonatomic, strong) UILabel *scanWhiteClipValueLabel;
@property (nonatomic, strong) UISlider *scanWhiteClipSlider;
@property (nonatomic, strong) UISegmentedControl *inkBoldnessControl;
@property (nonatomic, strong) UIButton *resetStudyButton;

/* Tab 2: Page / Crop & Flow controls */
@property (nonatomic, strong) UILabel *marginValueLabel;
@property (nonatomic, strong) NSMutableArray<UIButton *> *marginButtons;
@property (nonatomic, strong) UISegmentedControl *columnsControl;
@property (nonatomic, strong) UISegmentedControl *alignmentControl;
@property (nonatomic, strong) UILabel *paragraphSpacingValueLabel;
@property (nonatomic, strong) UISlider *paragraphSpacingSlider;
@property (nonatomic, strong) UISegmentedControl *firstLineIndentControl;
@property (nonatomic, strong) UIButton *hyphenationRowButton;
@property (nonatomic, strong) K93TouchTargetSwitch *hyphenationSwitch;
@property (nonatomic, strong) UIButton *overrideStylesRowButton;
@property (nonatomic, strong) K93TouchTargetSwitch *overrideStylesSwitch;
@property (nonatomic, strong) UIButton *rememberRowButton;
@property (nonatomic, strong) K93TouchTargetSwitch *rememberPerBookSwitch;
@property (nonatomic, strong) UISegmentedControl *tapProfileControl;
@property (nonatomic, strong) UILabel *tapProfileDescLabel;
@property (nonatomic, strong) UISegmentedControl *rightEdgeGestureControl;
@property (nonatomic, strong) UILabel *rightEdgeGestureDescLabel;

@property (nonatomic, strong) NSMutableArray<UIButton *> *pdfCropButtons;
@property (nonatomic, strong) UIButton *manualCropButton;
@property (nonatomic, strong) UISegmentedControl *articleFlowControl;
@property (nonatomic, strong) UISegmentedControl *pdfDirectionControl;
@property (nonatomic, strong) UIButton *zoomLockRowButton;
@property (nonatomic, strong) K93TouchTargetSwitch *zoomLockSwitch;

@property (nonatomic, strong) UISegmentedControl *directionControl;
@property (nonatomic, strong) UIButton *spreadRowButton;
@property (nonatomic, strong) K93TouchTargetSwitch *spreadSwitch;
@property (nonatomic, strong) UIButton *cbzAutoCropRowButton;
@property (nonatomic, strong) K93TouchTargetSwitch *cbzAutoCropSwitch;

@property (nonatomic, strong) UIButton *footerRowButton;
@property (nonatomic, strong) K93TouchTargetSwitch *footerSwitch;
@property (nonatomic, strong) UIButton *progressBarRowButton;
@property (nonatomic, strong) K93TouchTargetSwitch *progressBarSwitch;
@end

@implementation K93SettingsPanel

- (instancetype)initWithSettings:(K93BookSettings *)settings mode:(K93SettingsPanelMode)mode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _settings = [settings copy];
        _settings.fontFamily = [K93FontManager normalizedFontFamily:_settings.fontFamily];
        if (_settings.scanContrast < 1.0 || _settings.scanContrast > 2.0) {
            _settings.scanContrast = 1.0;
        }
        if (_settings.scanWhiteClip < 200 || _settings.scanWhiteClip > 255) {
            _settings.scanWhiteClip = 255;
        }
        if (_settings.paragraphSpacing < 0.0 || _settings.paragraphSpacing > 1.2) {
            _settings.paragraphSpacing = 0.4;
        }
        if (_settings.firstLineIndent < 0.0 || _settings.firstLineIndent > 48.0) {
            _settings.firstLineIndent = 0.0;
        }
        _mode = mode;
        _showProgressBar = YES;
        _rememberPerBook = _settings.rememberPerBook;
        _tapProfile = [K93ReaderChrome savedTapProfile];
        _rightEdgeGesture = [K93ReaderChrome savedRightEdgeGesture];
        _themeButtons = [NSMutableArray array];
        _fontButtons = [NSMutableArray array];
        _marginButtons = [NSMutableArray array];
        _pdfCropButtons = [NSMutableArray array];
        [self loadFontFamilyGroups];
        self.title = (mode == K93SettingsPanelModePDF) ? @"View & Crop" : @"Appearance & Layout";
        self.preferredContentSize = CGSizeMake(kK93PopoverWidth, kK93PopoverHeight);
    }
    return self;
}

- (void)loadFontFamilyGroups {
    NSArray<NSString *> *bundled = [K93FontManager bundledFontFamilies] ?: @[];
    NSArray<NSString *> *custom = [K93FontManager customFontFamilies] ?: @[];
    NSArray<NSString *> *system = [K93FontManager systemFontFamilies] ?: @[];

    NSMutableArray<NSString *> *ordered = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    NSUInteger bCount = 0;
    for (NSString *f in bundled) {
        if (f.length > 0 && ![seen containsObject:f]) {
            [ordered addObject:f];
            [seen addObject:f];
            bCount++;
        }
    }
    NSUInteger cCount = 0;
    for (NSString *f in custom) {
        if (f.length > 0 && ![seen containsObject:f]) {
            [ordered addObject:f];
            [seen addObject:f];
            cCount++;
        }
    }
    for (NSString *f in system) {
        if (f.length > 0 && ![seen containsObject:f]) {
            [ordered addObject:f];
            [seen addObject:f];
        }
    }
    if (ordered.count == 0) {
        ordered = [[K93FontManager availableFontFamilies] mutableCopy] ?: [NSMutableArray array];
    }
    self.bundledFontCount = bCount;
    self.customFontCount = cCount;
    self.fontFamilies = [ordered copy];
}

- (void)setRememberPerBook:(BOOL)rememberPerBook {
    _rememberPerBook = rememberPerBook;
    self.settings.rememberPerBook = rememberPerBook;
    if (self.rememberPerBookSwitch) {
        self.rememberPerBookSwitch.on = rememberPerBook;
    }
}

- (void)setShowProgressBar:(BOOL)showProgressBar {
    _showProgressBar = showProgressBar;
    if (self.progressBarSwitch) {
        self.progressBarSwitch.on = showProgressBar;
    }
}

- (void)setTapProfile:(K93TapProfile)tapProfile {
    _tapProfile = k93_tap_profile_normalize((int)tapProfile);
    if (self.tapProfileControl) {
        self.tapProfileControl.selectedSegmentIndex = (NSInteger)_tapProfile;
    }
    if (self.tapProfileDescLabel) {
        self.tapProfileDescLabel.text = [NSString stringWithUTF8String:k93_tap_profile_description(_tapProfile)];
    }
}

- (void)setRightEdgeGesture:(K93RightEdgeGesture)rightEdgeGesture {
    _rightEdgeGesture = k93_right_edge_gesture_normalize((int)rightEdgeGesture);
    if (self.rightEdgeGestureControl) {
        self.rightEdgeGestureControl.selectedSegmentIndex = (NSInteger)_rightEdgeGesture;
    }
    if (self.rightEdgeGestureDescLabel) {
        self.rightEdgeGestureDescLabel.text = [NSString stringWithUTF8String:k93_right_edge_gesture_description(_rightEdgeGesture)];
    }
}

- (void)presentAsPopoverFromViewController:(UIViewController *)presenter
                                sourceView:(UIView *)sourceView
                                sourceRect:(CGRect)sourceRect {
    if (!presenter) return;
    self.modalPresentationStyle = UIModalPresentationPopover;
    self.preferredContentSize = CGSizeMake(kK93PopoverWidth, kK93PopoverHeight);

    UIPopoverPresentationController *pop = self.popoverPresentationController;
    if (pop) {
        K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
        pop.delegate = self;
        pop.sourceView = sourceView ?: presenter.view;
        pop.sourceRect = CGRectIsEmpty(sourceRect)
            ? CGRectMake(CGRectGetWidth(pop.sourceView.bounds) - 56.0, 22.0, 44.0, 44.0)
            : sourceRect;
        pop.permittedArrowDirections = UIPopoverArrowDirectionUp | UIPopoverArrowDirectionAny;
        pop.backgroundColor = theme.elevatedColor;
    }

    [presenter presentViewController:self animated:YES completion:nil];
}

- (void)presentAsFloatingCardFromViewController:(UIViewController *)presenter
                                     anchorRect:(CGRect)anchorRect {
    [self presentAsPopoverFromViewController:presenter
                                  sourceView:presenter.view
                                  sourceRect:anchorRect];
}

- (void)dismissFloatingCardAnimated:(BOOL)animated {
    [self dismissViewControllerAnimated:animated completion:nil];
}

#pragma mark - UIPopoverPresentationControllerDelegate

- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller {
    (void)controller;
    return UIModalPresentationNone;
}

#pragma mark - Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.preferredContentSize = CGSizeMake(kK93PopoverWidth, kK93PopoverHeight);

    if (self.navigationController != nil) {
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(closePanel)];
    }

    /* Adaptive Segmented Tabs Header: PDF/DjVu uses "View | Crop & Flow"; Text/CBZ uses "Type | Page" */
    NSArray<NSString *> *tabTitles = (self.mode == K93SettingsPanelModePDF)
        ? @[@"View", @"Crop & Flow"]
        : @[@"Type", @"Page"];

    self.tabHeaderView = [[UIView alloc] initWithFrame:CGRectZero];
    self.tabSegmentControl = [[UISegmentedControl alloc] initWithItems:tabTitles];
    self.tabSegmentControl.selectedSegmentIndex = 0;
    [self.tabSegmentControl addTarget:self action:@selector(tabChanged:) forControlEvents:UIControlEventValueChanged];
    [self.tabHeaderView addSubview:self.tabSegmentControl];

    self.tabDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.tabHeaderView addSubview:self.tabDivider];
    [self.view addSubview:self.tabHeaderView];

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.showsVerticalScrollIndicator = YES;
    [self.view addSubview:self.scrollView];

    self.typeContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.pageContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.pageContainer.hidden = YES;
    [self.scrollView addSubview:self.typeContainer];
    [self.scrollView addSubview:self.pageContainer];

    [self buildTypeControls];
    [self buildPageControls];
    [self applyCurrentThemeColors];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutControls];
}

- (void)closePanel {
    [self dismissFloatingCardAnimated:YES];
}

- (UILabel *)sectionLabelInView:(UIView *)container text:(NSString *)text tag:(NSInteger)tag {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = text;
    lbl.font = [UIFont boldSystemFontOfSize:11.0];
    lbl.tag = tag;
    [container addSubview:lbl];
    return lbl;
}

- (UIButton *)makeSwitchRowInView:(UIView *)container
                            title:(NSString *)title
                         labelTag:(NSInteger)labelTag
                       rowAction:(SEL)rowAction
                   outSwitchView:(K93TouchTargetSwitch * _Nonnull * _Nonnull)outSwitch
                    switchAction:(SEL)switchAction
                       initialOn:(BOOL)initialOn {
    UIButton *rowBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    rowBtn.backgroundColor = [UIColor clearColor];
    [rowBtn addTarget:self action:rowAction forControlEvents:UIControlEventTouchUpInside];
    [container addSubview:rowBtn];

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = title;
    lbl.font = [UIFont systemFontOfSize:14.0];
    lbl.tag = labelTag;
    lbl.userInteractionEnabled = NO;
    [container addSubview:lbl];

    K93TouchTargetSwitch *sw = [[K93TouchTargetSwitch alloc] initWithFrame:CGRectZero];
    sw.on = initialOn;
    [sw addTarget:self action:switchAction forControlEvents:UIControlEventValueChanged];
    [container addSubview:sw];

    *outSwitch = sw;
    return rowBtn;
}

#pragma mark - Tab 1: Type (Text/CBZ) or View (PDF/DjVu) Controls

- (void)buildTypeControls {
    UIView *c = self.typeContainer;

    /* Brightness */
    [self sectionLabelInView:c text:@"BRIGHTNESS" tag:100];
    self.brightnessValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.brightnessValueLabel.font = [UIFont systemFontOfSize:12.0];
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

    /* 5 Calibrated Theme Swatches */
    NSString *themeTitle = (self.mode == K93SettingsPanelModePDF) ? @"THEME LUT" : @"THEME";
    [self sectionLabelInView:c text:themeTitle tag:101];
    NSArray<K93Theme *> *themes = [K93Theme allThemes];
    for (K93Theme *t in themes) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = (NSInteger)t.mode;
        [btn setTitle:t.shortDisplayName forState:UIControlStateNormal];
        [btn setTitleColor:t.inkColor forState:UIControlStateNormal];
        btn.backgroundColor = t.canvasColor;
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:12.0];
        btn.titleLabel.adjustsFontSizeToFitWidth = YES;
        btn.titleLabel.minimumScaleFactor = 0.8;
        btn.layer.cornerRadius = 8.0;
        btn.layer.borderWidth = 1.5;
        btn.accessibilityLabel = t.displayName;
        [btn addTarget:self action:@selector(themeTapped:) forControlEvents:UIControlEventTouchUpInside];
        [c addSubview:btn];
        [self.themeButtons addObject:btn];
    }

    if (self.mode == K93SettingsPanelModeText) {
        /* Font Picker (Bundled + Custom + System via K93FontManager) */
        [self sectionLabelInView:c text:@"TYPEFACE" tag:103];
        if (self.customFontCount > 0) {
            [self sectionLabelInView:c text:@"CUSTOM FONTS" tag:105];
            [self sectionLabelInView:c text:@"SYSTEM FONTS" tag:106];
        }
        for (NSUInteger i = 0; i < self.fontFamilies.count; i++) {
            NSString *fam = self.fontFamilies[i];
            NSString *label = [K93FontManager displayNameForFontFamily:fam];
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.tag = (NSInteger)i;
            [btn setTitle:label forState:UIControlStateNormal];
            UIFont *preview = [K93FontManager uiFontForFamily:fam size:13.5 bold:NO italic:NO];
            btn.titleLabel.font = preview;
            btn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
            btn.contentEdgeInsets = UIEdgeInsetsMake(0.0, 6.0, 0.0, 6.0);
            btn.layer.cornerRadius = 8.0;
            btn.layer.borderWidth = k93_settingsOnePixel();
            [btn addTarget:self action:@selector(fontTapped:) forControlEvents:UIControlEventTouchUpInside];
            [c addSubview:btn];
            [self.fontButtons addObject:btn];
        }

        /* Text Size: A- / 19pt / A+ */
        [self sectionLabelInView:c text:@"TEXT SIZE" tag:102];
        self.fontSizePill = [[UIView alloc] initWithFrame:CGRectZero];
        self.fontSizePill.layer.cornerRadius = 8.0;
        self.fontSizePill.layer.borderWidth = k93_settingsOnePixel();
        self.fontSizePill.clipsToBounds = YES;
        [c addSubview:self.fontSizePill];

        self.fontDecButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [self.fontDecButton setTitle:@"A-" forState:UIControlStateNormal];
        self.fontDecButton.titleLabel.font = [UIFont boldSystemFontOfSize:14.0];
        [self.fontDecButton addTarget:self action:@selector(fontSizeDecrement) forControlEvents:UIControlEventTouchUpInside];
        [self.fontSizePill addSubview:self.fontDecButton];

        self.fontSizeValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.fontSizeValueLabel.font = [UIFont boldSystemFontOfSize:14.0];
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

        /* Line Height */
        [self sectionLabelInView:c text:@"LINE HEIGHT" tag:104];
        self.lineHeightValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.lineHeightValueLabel.font = [UIFont systemFontOfSize:12.0];
        self.lineHeightValueLabel.textAlignment = NSTextAlignmentRight;
        self.lineHeightValueLabel.tag = 204;
        [c addSubview:self.lineHeightValueLabel];

        self.lineHeightSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.lineHeightSlider.minimumValue = 1.10f;
        self.lineHeightSlider.maximumValue = 1.80f;
        self.lineHeightSlider.value = (float)self.settings.lineHeight;
        [self.lineHeightSlider addTarget:self action:@selector(lineHeightChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.lineHeightSlider];
    } else if (self.mode == K93SettingsPanelModePDF) {
        /* Scan Contrast (1.0 .. 2.0) */
        [self sectionLabelInView:c text:@"SCAN CONTRAST" tag:110];
        self.scanContrastValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.scanContrastValueLabel.font = [UIFont systemFontOfSize:12.0];
        self.scanContrastValueLabel.textAlignment = NSTextAlignmentRight;
        self.scanContrastValueLabel.tag = 210;
        [c addSubview:self.scanContrastValueLabel];

        self.scanContrastSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.scanContrastSlider.minimumValue = 1.0f;
        self.scanContrastSlider.maximumValue = 2.0f;
        self.scanContrastSlider.value = (float)self.settings.scanContrast;
        self.scanContrastSlider.continuous = NO;
        [self.scanContrastSlider addTarget:self action:@selector(scanContrastChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.scanContrastSlider];

        /* White-Clip Dewatermark (200 .. 255) */
        [self sectionLabelInView:c text:@"WHITE-CLIP DEWATERMARK" tag:111];
        self.scanWhiteClipValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.scanWhiteClipValueLabel.font = [UIFont systemFontOfSize:12.0];
        self.scanWhiteClipValueLabel.textAlignment = NSTextAlignmentRight;
        self.scanWhiteClipValueLabel.tag = 211;
        [c addSubview:self.scanWhiteClipValueLabel];

        self.scanWhiteClipSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.scanWhiteClipSlider.minimumValue = 200.0f;
        self.scanWhiteClipSlider.maximumValue = 255.0f;
        self.scanWhiteClipSlider.value = (float)self.settings.scanWhiteClip;
        self.scanWhiteClipSlider.continuous = NO;
        [self.scanWhiteClipSlider addTarget:self action:@selector(scanWhiteClipChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.scanWhiteClipSlider];

        /* Ink Boldness (Off / Light / Strong) */
        [self sectionLabelInView:c text:@"INK BOLDNESS" tag:112];
        self.inkBoldnessControl = [[UISegmentedControl alloc] initWithItems:@[@"Off", @"Light", @"Strong"]];
        NSInteger bIdx = (NSInteger)self.settings.inkBoldness;
        if (bIdx < 0 || bIdx > 2) bIdx = 0;
        self.inkBoldnessControl.selectedSegmentIndex = bIdx;
        [self.inkBoldnessControl addTarget:self action:@selector(inkBoldnessChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.inkBoldnessControl];

        /* Reset Scan Enhancements */
        self.resetStudyButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [self.resetStudyButton setTitle:@"Reset Scan Enhancements" forState:UIControlStateNormal];
        self.resetStudyButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
        self.resetStudyButton.layer.cornerRadius = 8.0;
        self.resetStudyButton.layer.borderWidth = k93_settingsOnePixel();
        [self.resetStudyButton addTarget:self action:@selector(resetStudyTapped) forControlEvents:UIControlEventTouchUpInside];
        [c addSubview:self.resetStudyButton];
    }

    [self refreshValueLabels];
}

#pragma mark - Tab 2: Page (Text/CBZ) or Crop & Flow (PDF/DjVu) Controls

- (void)buildPageControls {
    UIView *c = self.pageContainer;

    if (self.mode == K93SettingsPanelModeText) {
        /* Margins: Narrow 48pt / Medium 72pt / Wide 96pt */
        [self sectionLabelInView:c text:@"MARGINS" tag:120];
        self.marginValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.marginValueLabel.font = [UIFont systemFontOfSize:12.0];
        self.marginValueLabel.textAlignment = NSTextAlignmentRight;
        self.marginValueLabel.tag = 220;
        [c addSubview:self.marginValueLabel];

        NSArray<NSString *> *marginTitles = @[@"Narrow", @"Medium", @"Wide"];
        const NSInteger marginValues[3] = { 48, 72, 96 };
        for (NSUInteger i = 0; i < 3; i++) {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.tag = marginValues[i];
            [btn setTitle:marginTitles[i] forState:UIControlStateNormal];
            btn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
            btn.layer.cornerRadius = 8.0;
            btn.layer.borderWidth = k93_settingsOnePixel();
            [btn addTarget:self action:@selector(marginPresetTapped:) forControlEvents:UIControlEventTouchUpInside];
            [c addSubview:btn];
            [self.marginButtons addObject:btn];
        }

        /* Columns: Auto / 1 / 2 */
        [self sectionLabelInView:c text:@"COLUMNS" tag:121];
        self.columnsControl = [[UISegmentedControl alloc] initWithItems:@[@"Auto", @"1", @"2"]];
        NSInteger colSel = (NSInteger)self.settings.columnMode;
        if (colSel < 0 || colSel > 2) colSel = 0;
        self.columnsControl.selectedSegmentIndex = colSel;
        [self.columnsControl addTarget:self action:@selector(columnsChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.columnsControl];

        /* Alignment: Left / Justified */
        [self sectionLabelInView:c text:@"ALIGNMENT" tag:122];
        self.alignmentControl = [[UISegmentedControl alloc] initWithItems:@[@"Left", @"Justified"]];
        self.alignmentControl.selectedSegmentIndex = (self.settings.textAlignment == K93TextAlignmentJustified) ? 1 : 0;
        [self.alignmentControl addTarget:self action:@selector(alignmentChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.alignmentControl];

        /* Paragraph Spacing: 0.0em - 1.2em */
        [self sectionLabelInView:c text:@"PARAGRAPH SPACING" tag:123];
        self.paragraphSpacingValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.paragraphSpacingValueLabel.font = [UIFont systemFontOfSize:12.0];
        self.paragraphSpacingValueLabel.textAlignment = NSTextAlignmentRight;
        self.paragraphSpacingValueLabel.tag = 229;
        [c addSubview:self.paragraphSpacingValueLabel];

        self.paragraphSpacingSlider = [[UISlider alloc] initWithFrame:CGRectZero];
        self.paragraphSpacingSlider.minimumValue = 0.0f;
        self.paragraphSpacingSlider.maximumValue = 1.2f;
        self.paragraphSpacingSlider.value = (float)self.settings.paragraphSpacing;
        [self.paragraphSpacingSlider addTarget:self action:@selector(paragraphSpacingChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.paragraphSpacingSlider];

        /* First-Line Indent: 0pt / 16pt / 24pt */
        [self sectionLabelInView:c text:@"FIRST-LINE INDENT" tag:124];
        self.firstLineIndentControl = [[UISegmentedControl alloc] initWithItems:@[@"0pt", @"16pt", @"24pt"]];
        NSInteger indSel = 0;
        if (self.settings.firstLineIndent >= 20.0) {
            indSel = 2;
        } else if (self.settings.firstLineIndent >= 8.0) {
            indSel = 1;
        }
        self.firstLineIndentControl.selectedSegmentIndex = indSel;
        [self.firstLineIndentControl addTarget:self action:@selector(firstLineIndentChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.firstLineIndentControl];

        /* Hyphenation */
        K93TouchTargetSwitch *hySw = nil;
        self.hyphenationRowButton = [self makeSwitchRowInView:c
                                                        title:@"Soft Hyphenation"
                                                     labelTag:230
                                                    rowAction:@selector(toggleHyphenationRow)
                                                outSwitchView:&hySw
                                                 switchAction:@selector(hyphenationChanged:)
                                                    initialOn:self.settings.hyphenationEnabled];
        self.hyphenationSwitch = hySw;

        /* Override Publisher Styles */
        K93TouchTargetSwitch *ovSw = nil;
        self.overrideStylesRowButton = [self makeSwitchRowInView:c
                                                           title:@"Override Publisher Styles"
                                                        labelTag:231
                                                       rowAction:@selector(toggleOverrideStylesRow)
                                                   outSwitchView:&ovSw
                                                    switchAction:@selector(overrideStylesChanged:)
                                                       initialOn:self.settings.overridePublisherStyles];
        self.overrideStylesSwitch = ovSw;

        /* Remember Per-Book */
        K93TouchTargetSwitch *remSw = nil;
        self.rememberRowButton = [self makeSwitchRowInView:c
                                                     title:@"Remember Per-Book"
                                                  labelTag:223
                                                 rowAction:@selector(toggleRememberRow)
                                             outSwitchView:&remSw
                                              switchAction:@selector(rememberPerBookChanged:)
                                                 initialOn:self.rememberPerBook];
        self.rememberPerBookSwitch = remSw;
    } else if (self.mode == K93SettingsPanelModePDF) {
        [self sectionLabelInView:c text:@"PAGE FIT & CROP" tag:120];
        NSArray<NSString *> *titles = @[@"Fit Page", @"Fit Width", @"Auto Crop", @"Odd / Even"];
        const NSInteger modeValues[4] = {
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
            btn.layer.cornerRadius = 8.0;
            btn.layer.borderWidth = k93_settingsOnePixel();
            [btn addTarget:self action:@selector(pdfCropButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
            [c addSubview:btn];
            [self.pdfCropButtons addObject:btn];
        }

        self.manualCropButton = [UIButton buttonWithType:UIButtonTypeCustom];
        BOOL isManual = (self.settings.pdfCropMode == K93PDFCropModeManual ||
                         self.settings.pdfCropMode == K93PDFCropModeManualOddEven);
        NSString *manualTitle = isManual
            ? ((self.settings.pdfCropMode == K93PDFCropModeManualOddEven) ? @"Manual Crop (Odd/Even)" : @"Manual Crop (Active)")
            : @"Edit Manual Crop...";
        [self.manualCropButton setTitle:manualTitle forState:UIControlStateNormal];
        self.manualCropButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.5];
        self.manualCropButton.layer.cornerRadius = 8.0;
        self.manualCropButton.layer.borderWidth = k93_settingsOnePixel();
        [self.manualCropButton addTarget:self action:@selector(manualCropTapped) forControlEvents:UIControlEventTouchUpInside];
        [c addSubview:self.manualCropButton];

        /* Article Flow: Off | 2-Col | Quad */
        [self sectionLabelInView:c text:@"ARTICLE FLOW" tag:121];
        self.articleFlowControl = [[UISegmentedControl alloc] initWithItems:@[@"Off", @"2-Col", @"Quad"]];
        NSInteger afIdx = (NSInteger)self.settings.articleFlow;
        if (afIdx < 0 || afIdx > 2) afIdx = 0;
        if (afIdx == 0 && self.settings.twoPageSpread) afIdx = 1;
        self.articleFlowControl.selectedSegmentIndex = afIdx;
        [self.articleFlowControl addTarget:self action:@selector(articleFlowChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.articleFlowControl];

        /* Flow Direction: LTR | RTL */
        [self sectionLabelInView:c text:@"FLOW DIRECTION" tag:122];
        self.pdfDirectionControl = [[UISegmentedControl alloc] initWithItems:@[@"Left to Right", @"Right to Left"]];
        self.pdfDirectionControl.selectedSegmentIndex = (self.settings.readingDirection == K93ReadingDirectionRTL) ? 1 : 0;
        [self.pdfDirectionControl addTarget:self action:@selector(directionChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.pdfDirectionControl];

        /* Zoom Lock */
        K93TouchTargetSwitch *zoomLockSw = nil;
        self.zoomLockRowButton = [self makeSwitchRowInView:c
                                                     title:@"Zoom Lock (Disable Swipe)"
                                                  labelTag:221
                                                 rowAction:@selector(toggleZoomLockRow)
                                             outSwitchView:&zoomLockSw
                                              switchAction:@selector(zoomLockChanged:)
                                                 initialOn:self.settings.zoomLock];
        self.zoomLockSwitch = zoomLockSw;
    } else if (self.mode == K93SettingsPanelModeCBZ) {
        [self sectionLabelInView:c text:@"READING DIRECTION" tag:122];
        self.directionControl = [[UISegmentedControl alloc] initWithItems:@[@"Left to Right", @"Manga (RTL)"]];
        self.directionControl.selectedSegmentIndex = (self.settings.readingDirection == K93ReadingDirectionRTL) ? 1 : 0;
        [self.directionControl addTarget:self action:@selector(directionChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.directionControl];

        K93TouchTargetSwitch *spreadSw = nil;
        self.spreadRowButton = [self makeSwitchRowInView:c
                                                   title:@"Landscape 2-Page Spread"
                                                labelTag:223
                                               rowAction:@selector(toggleSpreadRow)
                                           outSwitchView:&spreadSw
                                            switchAction:@selector(spreadChanged:)
                                               initialOn:self.settings.twoPageSpread];
        self.spreadSwitch = spreadSw;

        K93TouchTargetSwitch *cropSw = nil;
        self.cbzAutoCropRowButton = [self makeSwitchRowInView:c
                                                        title:@"Auto-Crop Comic Margins"
                                                     labelTag:224
                                                    rowAction:@selector(toggleCBZAutoCropRow)
                                                outSwitchView:&cropSw
                                                 switchAction:@selector(cbzAutoCropChanged:)
                                                    initialOn:(self.settings.pdfCropMode == K93PDFCropModeAutoCrop)];
        self.cbzAutoCropSwitch = cropSw;
    }

    /* Tap-Zone Profile selector (global, shared across all readers) */
    [self sectionLabelInView:c text:@"TAP ZONES" tag:125];
    NSMutableArray<NSString *> *tapTitles = [NSMutableArray arrayWithCapacity:K93TapProfileCount];
    for (int i = 0; i < (int)K93TapProfileCount; i++) {
        [tapTitles addObject:[NSString stringWithUTF8String:k93_tap_profile_short_name((K93TapProfile)i)]];
    }
    self.tapProfileControl = [[UISegmentedControl alloc] initWithItems:tapTitles];
    [self.tapProfileControl setTitleTextAttributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:11.5] }
                                          forState:UIControlStateNormal];
    self.tapProfileControl.selectedSegmentIndex = (NSInteger)k93_tap_profile_normalize((int)self.tapProfile);
    [self.tapProfileControl addTarget:self action:@selector(tapProfileChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.tapProfileControl];

    self.tapProfileDescLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.tapProfileDescLabel.font = [UIFont systemFontOfSize:11.0];
    self.tapProfileDescLabel.numberOfLines = 2;
    self.tapProfileDescLabel.tag = 127;
    self.tapProfileDescLabel.text = [NSString stringWithUTF8String:k93_tap_profile_description(self.tapProfile)];
    [c addSubview:self.tapProfileDescLabel];

    /* Optional Right Screen-Edge Gesture (Off default / Font Size / Page Scrub) */
    [self sectionLabelInView:c text:@"RIGHT-EDGE GESTURE" tag:128];
    NSMutableArray<NSString *> *edgeTitles = [NSMutableArray arrayWithCapacity:K93RightEdgeGestureCount];
    for (int i = 0; i < (int)K93RightEdgeGestureCount; i++) {
        [edgeTitles addObject:[NSString stringWithUTF8String:k93_right_edge_gesture_name((K93RightEdgeGesture)i)]];
    }
    self.rightEdgeGestureControl = [[UISegmentedControl alloc] initWithItems:edgeTitles];
    [self.rightEdgeGestureControl setTitleTextAttributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:11.5] }
                                                forState:UIControlStateNormal];
    self.rightEdgeGestureControl.selectedSegmentIndex = (NSInteger)k93_right_edge_gesture_normalize((int)self.rightEdgeGesture);
    [self.rightEdgeGestureControl addTarget:self action:@selector(rightEdgeGestureChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.rightEdgeGestureControl];

    self.rightEdgeGestureDescLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.rightEdgeGestureDescLabel.font = [UIFont systemFontOfSize:11.0];
    self.rightEdgeGestureDescLabel.numberOfLines = 2;
    self.rightEdgeGestureDescLabel.tag = 129;
    self.rightEdgeGestureDescLabel.text = [NSString stringWithUTF8String:k93_right_edge_gesture_description(self.rightEdgeGesture)];
    [c addSubview:self.rightEdgeGestureDescLabel];

    [self sectionLabelInView:c text:@"FOOTER" tag:126];

    K93TouchTargetSwitch *footerSw = nil;
    self.footerRowButton = [self makeSwitchRowInView:c
                                               title:@"Show Reading Footer"
                                            labelTag:227
                                           rowAction:@selector(toggleFooterRow)
                                       outSwitchView:&footerSw
                                        switchAction:@selector(footerChanged:)
                                           initialOn:self.settings.showFooter];
    self.footerSwitch = footerSw;

    K93TouchTargetSwitch *progSw = nil;
    self.progressBarRowButton = [self makeSwitchRowInView:c
                                                    title:@"Chapter Progress Track"
                                                 labelTag:228
                                                rowAction:@selector(toggleProgressBarRow)
                                            outSwitchView:&progSw
                                             switchAction:@selector(progressBarChanged:)
                                                initialOn:self.showProgressBar];
    self.progressBarSwitch = progSw;
    [self refreshValueLabels];
}

#pragma mark - Layout (All interactive controls >= 44 x 44pt)

- (CGFloat)layoutFontGridRange:(NSRange)range
                        startY:(CGFloat)y
                           pad:(CGFloat)pad
                        innerW:(CGFloat)innerW {
    if (range.length == 0) return y;
    CGFloat fGap = 8.0;
    NSInteger cols = 2;
    CGFloat fBtnW = floor((innerW - fGap * (CGFloat)(cols - 1)) / (CGFloat)cols);
    for (NSUInteger local = 0; local < range.length; local++) {
        NSUInteger idx = range.location + local;
        if (idx >= self.fontButtons.count) break;
        NSInteger row = (NSInteger)local / cols;
        NSInteger col = (NSInteger)local % cols;
        self.fontButtons[idx].frame = CGRectMake(pad + (CGFloat)col * (fBtnW + fGap),
                                                 y + (CGFloat)row * (kK93MinTouchSize + 8.0),
                                                 fBtnW,
                                                 kK93MinTouchSize);
    }
    NSInteger fontRows = ((NSInteger)range.length + cols - 1) / cols;
    return y + (CGFloat)fontRows * (kK93MinTouchSize + 8.0);
}

- (CGFloat)layoutTypeControlsForWidth:(CGFloat)w {
    CGFloat pad = 16.0;
    CGFloat innerW = MAX(200.0, w - pad * 2.0);
    CGFloat y = 12.0;
    UIView *c = self.typeContainer;

    /* Brightness */
    [c viewWithTag:100].frame = CGRectMake(pad, y, innerW * 0.65, 16.0);
    self.brightnessValueLabel.frame = CGRectMake(pad + innerW * 0.65, y, innerW * 0.35, 16.0);
    y += 18.0;

    self.brightLowIcon.frame = CGRectMake(pad, y + 12.0, 20.0, 20.0);
    self.brightHighIcon.frame = CGRectMake(pad + innerW - 22.0, y + 11.0, 22.0, 22.0);
    self.brightnessSlider.frame = CGRectMake(pad + 26.0, y, innerW - 54.0, kK93MinTouchSize);
    y += kK93MinTouchSize + 8.0;

    /* 5 Theme Swatches (each >= 52 x 44pt in 320pt popover) */
    [c viewWithTag:101].frame = CGRectMake(pad, y, innerW, 16.0);
    y += 20.0;

    NSUInteger themeCount = self.themeButtons.count;
    if (themeCount > 0) {
        CGFloat tGap = 7.0;
        CGFloat tBtnW = MAX(kK93MinTouchSize, floor((innerW - tGap * (CGFloat)(themeCount - 1)) / (CGFloat)themeCount));
        for (NSUInteger i = 0; i < themeCount; i++) {
            self.themeButtons[i].frame = CGRectMake(pad + (CGFloat)i * (tBtnW + tGap), y, tBtnW, kK93MinTouchSize);
        }
        y += kK93MinTouchSize + 14.0;
    }

    if (self.mode == K93SettingsPanelModeText) {
        /* Font Picker (Bundled + Custom + System) */
        [c viewWithTag:103].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;

        if (self.customFontCount > 0) {
            NSRange bundledRange = NSMakeRange(0, MIN(self.bundledFontCount, self.fontButtons.count));
            y = [self layoutFontGridRange:bundledRange startY:y pad:pad innerW:innerW];
            y += 4.0;

            [c viewWithTag:105].frame = CGRectMake(pad, y, innerW, 16.0);
            y += 20.0;
            NSUInteger customStart = bundledRange.location + bundledRange.length;
            NSRange customRange = NSMakeRange(customStart, MIN(self.customFontCount, self.fontButtons.count - customStart));
            y = [self layoutFontGridRange:customRange startY:y pad:pad innerW:innerW];
            y += 4.0;

            NSUInteger sysStart = customRange.location + customRange.length;
            UIView *sysHdr = [c viewWithTag:106];
            if (sysStart < self.fontButtons.count) {
                sysHdr.hidden = NO;
                sysHdr.frame = CGRectMake(pad, y, innerW, 16.0);
                y += 20.0;
                NSRange sysRange = NSMakeRange(sysStart, self.fontButtons.count - sysStart);
                y = [self layoutFontGridRange:sysRange startY:y pad:pad innerW:innerW];
            } else {
                sysHdr.hidden = YES;
            }
            y += 6.0;
        } else {
            y = [self layoutFontGridRange:NSMakeRange(0, self.fontButtons.count) startY:y pad:pad innerW:innerW];
            y += 6.0;
        }

        /* Text Size: A- / 19pt / A+ (>= 96 x 44pt per button) + Slider (44pt height) */
        [c viewWithTag:102].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;

        self.fontSizePill.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        CGFloat segW = floor(innerW / 3.0);
        self.fontDecButton.frame = CGRectMake(0.0, 0.0, segW, kK93MinTouchSize);
        self.fontSizeValueLabel.frame = CGRectMake(segW, 0.0, innerW - segW * 2.0, kK93MinTouchSize);
        self.fontIncButton.frame = CGRectMake(innerW - segW, 0.0, segW, kK93MinTouchSize);
        y += kK93MinTouchSize + 4.0;

        self.fontSizeSlider.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 8.0;

        /* Line Height */
        [c viewWithTag:104].frame = CGRectMake(pad, y, innerW * 0.55, 16.0);
        self.lineHeightValueLabel.frame = CGRectMake(pad + innerW * 0.55, y, innerW * 0.45, 16.0);
        y += 18.0;
        self.lineHeightSlider.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 12.0;
    } else if (self.mode == K93SettingsPanelModePDF) {
        /* Scan Contrast */
        [c viewWithTag:110].frame = CGRectMake(pad, y, innerW * 0.65, 16.0);
        self.scanContrastValueLabel.frame = CGRectMake(pad + innerW * 0.65, y, innerW * 0.35, 16.0);
        y += 18.0;
        self.scanContrastSlider.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 6.0;

        /* White-Clip Dewatermark */
        [c viewWithTag:111].frame = CGRectMake(pad, y, innerW * 0.70, 16.0);
        self.scanWhiteClipValueLabel.frame = CGRectMake(pad + innerW * 0.70, y, innerW * 0.30, 16.0);
        y += 18.0;
        self.scanWhiteClipSlider.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 8.0;

        /* Ink Boldness */
        [c viewWithTag:112].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;
        self.inkBoldnessControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 14.0;

        /* Reset Scan Enhancements */
        self.resetStudyButton.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 12.0;
    }

    c.frame = CGRectMake(0.0, 0.0, w, y);
    return y;
}

- (CGFloat)layoutSwitchRowAtY:(CGFloat)y
                          pad:(CGFloat)pad
                       innerW:(CGFloat)innerW
                    container:(UIView *)c
                    rowButton:(UIButton *)rowButton
                     labelTag:(NSInteger)labelTag
                   switchView:(UISwitch *)sw {
    rowButton.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
    [c viewWithTag:labelTag].frame = CGRectMake(pad, y, innerW - 64.0, kK93MinTouchSize);
    CGSize swSize = sw.intrinsicContentSize;
    CGFloat swW = (swSize.width > 1.0) ? swSize.width : 51.0;
    CGFloat swH = (swSize.height > 1.0) ? swSize.height : 31.0;
    sw.frame = CGRectMake(pad + innerW - swW, y + floor((kK93MinTouchSize - swH) * 0.5), swW, swH);
    return y + kK93MinTouchSize + 4.0;
}

- (CGFloat)layoutPageControlsForWidth:(CGFloat)w {
    CGFloat pad = 16.0;
    CGFloat innerW = MAX(200.0, w - pad * 2.0);
    CGFloat y = 12.0;
    CGFloat gap = 8.0;
    UIView *c = self.pageContainer;

    if (self.mode == K93SettingsPanelModeText) {
        /* Margins: Narrow 48pt / Medium 72pt / Wide 96pt */
        [c viewWithTag:120].frame = CGRectMake(pad, y, innerW * 0.65, 16.0);
        self.marginValueLabel.frame = CGRectMake(pad + innerW * 0.65, y, innerW * 0.35, 16.0);
        y += 20.0;

        CGFloat mBtnW = floor((innerW - gap * 2.0) / 3.0);
        for (NSUInteger i = 0; i < self.marginButtons.count; i++) {
            self.marginButtons[i].frame = CGRectMake(pad + (CGFloat)i * (mBtnW + gap), y, mBtnW, kK93MinTouchSize);
        }
        y += kK93MinTouchSize + 14.0;

        /* Columns: Auto / 1 / 2 */
        [c viewWithTag:121].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;
        self.columnsControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 14.0;

        /* Alignment: Left / Justified */
        [c viewWithTag:122].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;
        self.alignmentControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 12.0;

        /* Paragraph Spacing */
        [c viewWithTag:123].frame = CGRectMake(pad, y, innerW * 0.65, 16.0);
        self.paragraphSpacingValueLabel.frame = CGRectMake(pad + innerW * 0.65, y, innerW * 0.35, 16.0);
        y += 18.0;
        self.paragraphSpacingSlider.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 8.0;

        /* First-Line Indent */
        [c viewWithTag:124].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;
        self.firstLineIndentControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 10.0;

        /* Soft Hyphenation */
        y = [self layoutSwitchRowAtY:y pad:pad innerW:innerW container:c
                           rowButton:self.hyphenationRowButton
                            labelTag:230
                          switchView:self.hyphenationSwitch];

        /* Override Publisher Styles */
        y = [self layoutSwitchRowAtY:y pad:pad innerW:innerW container:c
                           rowButton:self.overrideStylesRowButton
                            labelTag:231
                          switchView:self.overrideStylesSwitch];

        /* Remember Per-Book */
        y = [self layoutSwitchRowAtY:y pad:pad innerW:innerW container:c
                           rowButton:self.rememberRowButton
                            labelTag:223
                          switchView:self.rememberPerBookSwitch];
        y += 8.0;
    } else if (self.mode == K93SettingsPanelModePDF) {
        [c viewWithTag:120].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;

        CGFloat halfW = floor((innerW - gap) * 0.5);
        for (NSUInteger i = 0; i < self.pdfCropButtons.count; i++) {
            NSInteger row = (NSInteger)(i / 2);
            NSInteger col = (NSInteger)(i % 2);
            self.pdfCropButtons[i].frame = CGRectMake(pad + (CGFloat)col * (halfW + gap),
                                                      y + (CGFloat)row * (kK93MinTouchSize + 8.0),
                                                      halfW,
                                                      kK93MinTouchSize);
        }
        y += 2.0 * (kK93MinTouchSize + 8.0);

        self.manualCropButton.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 14.0;

        [c viewWithTag:121].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;
        self.articleFlowControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 12.0;

        [c viewWithTag:122].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;
        self.pdfDirectionControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 10.0;

        y = [self layoutSwitchRowAtY:y pad:pad innerW:innerW container:c
                           rowButton:self.zoomLockRowButton
                            labelTag:221
                          switchView:self.zoomLockSwitch];
        y += 8.0;
    } else if (self.mode == K93SettingsPanelModeCBZ) {
        [c viewWithTag:122].frame = CGRectMake(pad, y, innerW, 16.0);
        y += 20.0;
        self.directionControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
        y += kK93MinTouchSize + 12.0;

        y = [self layoutSwitchRowAtY:y pad:pad innerW:innerW container:c
                           rowButton:self.spreadRowButton
                            labelTag:223
                          switchView:self.spreadSwitch];
        y = [self layoutSwitchRowAtY:y pad:pad innerW:innerW container:c
                           rowButton:self.cbzAutoCropRowButton
                            labelTag:224
                          switchView:self.cbzAutoCropSwitch];
        y += 8.0;
    }

    /* Tap Zones */
    [c viewWithTag:125].frame = CGRectMake(pad, y, innerW, 16.0);
    y += 20.0;
    self.tapProfileControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
    y += kK93MinTouchSize + 4.0;
    self.tapProfileDescLabel.frame = CGRectMake(pad, y, innerW, 28.0);
    y += 32.0;

    /* Right-Edge Gesture */
    [c viewWithTag:128].frame = CGRectMake(pad, y, innerW, 16.0);
    y += 20.0;
    self.rightEdgeGestureControl.frame = CGRectMake(pad, y, innerW, kK93MinTouchSize);
    y += kK93MinTouchSize + 4.0;
    self.rightEdgeGestureDescLabel.frame = CGRectMake(pad, y, innerW, 26.0);
    y += 30.0;

    [c viewWithTag:126].frame = CGRectMake(pad, y, innerW, 16.0);
    y += 20.0;

    y = [self layoutSwitchRowAtY:y pad:pad innerW:innerW container:c
                       rowButton:self.footerRowButton
                        labelTag:227
                      switchView:self.footerSwitch];
    y = [self layoutSwitchRowAtY:y pad:pad innerW:innerW container:c
                       rowButton:self.progressBarRowButton
                        labelTag:228
                      switchView:self.progressBarSwitch];
    y += 8.0;

    c.frame = CGRectMake(0.0, 0.0, w, y);
    return y;
}

- (void)layoutControls {
    CGRect bounds = self.view.bounds;
    CGFloat bw = CGRectGetWidth(bounds);
    CGFloat bh = CGRectGetHeight(bounds);
    CGFloat topY = self.topLayoutGuide.length;
    CGFloat headerH = 56.0;
    CGFloat px = k93_settingsOnePixel();

    self.tabHeaderView.frame = CGRectMake(0.0, topY, bw, headerH);
    self.tabSegmentControl.frame = CGRectMake(16.0, 6.0, MAX(120.0, bw - 32.0), kK93MinTouchSize);
    self.tabDivider.frame = CGRectMake(0.0, headerH - px, bw, px);

    CGFloat typeH = [self layoutTypeControlsForWidth:bw];
    CGFloat pageH = [self layoutPageControlsForWidth:bw];
    CGFloat activeH = (self.tabSegmentControl.selectedSegmentIndex == 0) ? typeH : pageH;

    self.scrollView.frame = CGRectMake(0.0, topY + headerH, bw, MAX(40.0, bh - topY - headerH));
    self.scrollView.contentSize = CGSizeMake(bw, activeH);
}

#pragma mark - Theme Styling (ZERO blur / ZERO shadows / matched iOS 8 popover arrow)

- (void)applyLabelColorsInContainer:(UIView *)container theme:(K93Theme *)theme {
    for (UIView *sub in container.subviews) {
        if ([sub isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)sub;
            lbl.textColor = (lbl.tag >= 100 && lbl.tag < 200) ? theme.mutedColor : theme.inkColor;
        }
    }
}

- (NSInteger)nearestMarginPreset {
    CGFloat m = self.settings.marginHorizontal;
    if (m <= 60.0) return 48;
    if (m <= 84.0) return 72;
    return 96;
}

- (void)applyCurrentThemeColors {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    UIColor *elevated = theme.elevatedColor;
    UIColor *selText = theme.libraryChipSelectedTextColor;
    CGFloat px = k93_settingsOnePixel();

    self.popoverPresentationController.backgroundColor = elevated;

    self.view.backgroundColor = elevated;
    self.tabHeaderView.backgroundColor = elevated;
    self.scrollView.backgroundColor = elevated;
    self.typeContainer.backgroundColor = elevated;
    self.pageContainer.backgroundColor = elevated;

    self.tabDivider.backgroundColor = theme.hairlineColor;
    self.tabSegmentControl.tintColor = theme.accentColor;

    [self applyLabelColorsInContainer:self.typeContainer theme:theme];
    [self applyLabelColorsInContainer:self.pageContainer theme:theme];

    self.brightLowIcon.tintColor = theme.mutedColor;
    self.brightHighIcon.tintColor = theme.inkColor;
    self.brightnessSlider.minimumTrackTintColor = theme.accentColor;
    self.brightnessSlider.maximumTrackTintColor = theme.hairlineColor;

    for (UIButton *btn in self.themeButtons) {
        BOOL sel = (btn.tag == (NSInteger)self.settings.themeMode);
        btn.layer.borderWidth = sel ? 2.5 : px;
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.hairlineColor.CGColor;
    }

    self.fontSizePill.backgroundColor = theme.canvasColor;
    self.fontSizePill.layer.borderColor = theme.hairlineColor.CGColor;
    [self.fontDecButton setTitleColor:theme.inkColor forState:UIControlStateNormal];
    [self.fontIncButton setTitleColor:theme.inkColor forState:UIControlStateNormal];
    self.fontSizeValueLabel.textColor = theme.accentColor;

    NSString *normCurrentFont = [K93FontManager normalizedFontFamily:self.settings.fontFamily];
    for (NSUInteger i = 0; i < self.fontButtons.count; i++) {
        UIButton *btn = self.fontButtons[i];
        BOOL sel = [self.fontFamilies[i] isEqualToString:normCurrentFont];
        btn.backgroundColor = sel ? theme.accentColor : theme.canvasColor;
        [btn setTitleColor:(sel ? selText : theme.inkColor) forState:UIControlStateNormal];
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.hairlineColor.CGColor;
    }

    NSInteger activeMarginPreset = [self nearestMarginPreset];
    for (UIButton *btn in self.marginButtons) {
        BOOL sel = (btn.tag == activeMarginPreset);
        btn.backgroundColor = sel ? theme.accentColor : theme.canvasColor;
        [btn setTitleColor:(sel ? selText : theme.inkColor) forState:UIControlStateNormal];
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.hairlineColor.CGColor;
    }

    for (UIButton *btn in self.pdfCropButtons) {
        BOOL sel = (btn.tag == (NSInteger)self.settings.pdfCropMode);
        btn.backgroundColor = sel ? theme.accentColor : theme.canvasColor;
        [btn setTitleColor:(sel ? selText : theme.inkColor) forState:UIControlStateNormal];
        btn.layer.borderColor = sel ? theme.accentColor.CGColor : theme.hairlineColor.CGColor;
    }

    BOOL isManual = (self.settings.pdfCropMode == K93PDFCropModeManual ||
                     self.settings.pdfCropMode == K93PDFCropModeManualOddEven);
    self.manualCropButton.backgroundColor = isManual ? theme.accentColor : theme.canvasColor;
    [self.manualCropButton setTitleColor:(isManual ? selText : theme.inkColor) forState:UIControlStateNormal];
    self.manualCropButton.layer.borderColor = isManual ? theme.accentColor.CGColor : theme.hairlineColor.CGColor;

    self.resetStudyButton.backgroundColor = theme.canvasColor;
    [self.resetStudyButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
    self.resetStudyButton.layer.borderColor = theme.hairlineColor.CGColor;

    self.fontSizeSlider.minimumTrackTintColor = theme.accentColor;
    self.fontSizeSlider.maximumTrackTintColor = theme.hairlineColor;
    self.lineHeightSlider.minimumTrackTintColor = theme.accentColor;
    self.lineHeightSlider.maximumTrackTintColor = theme.hairlineColor;
    self.paragraphSpacingSlider.minimumTrackTintColor = theme.accentColor;
    self.paragraphSpacingSlider.maximumTrackTintColor = theme.hairlineColor;
    self.scanContrastSlider.minimumTrackTintColor = theme.accentColor;
    self.scanContrastSlider.maximumTrackTintColor = theme.hairlineColor;
    self.scanWhiteClipSlider.minimumTrackTintColor = theme.accentColor;
    self.scanWhiteClipSlider.maximumTrackTintColor = theme.hairlineColor;

    self.inkBoldnessControl.tintColor = theme.accentColor;
    self.articleFlowControl.tintColor = theme.accentColor;
    self.pdfDirectionControl.tintColor = theme.accentColor;
    self.columnsControl.tintColor = theme.accentColor;
    self.alignmentControl.tintColor = theme.accentColor;
    self.firstLineIndentControl.tintColor = theme.accentColor;
    self.tapProfileControl.tintColor = theme.accentColor;
    self.rightEdgeGestureControl.tintColor = theme.accentColor;
    self.directionControl.tintColor = theme.accentColor;

    self.hyphenationSwitch.onTintColor = theme.accentColor;
    self.overrideStylesSwitch.onTintColor = theme.accentColor;
    self.rememberPerBookSwitch.onTintColor = theme.accentColor;
    self.zoomLockSwitch.onTintColor = theme.accentColor;
    self.spreadSwitch.onTintColor = theme.accentColor;
    self.cbzAutoCropSwitch.onTintColor = theme.accentColor;
    self.footerSwitch.onTintColor = theme.accentColor;
    self.progressBarSwitch.onTintColor = theme.accentColor;
}

- (void)refreshValueLabels {
    self.brightnessValueLabel.text = [NSString stringWithFormat:@"%d%%", (int)roundf(self.brightnessSlider.value * 100.0f)];
    self.fontSizeValueLabel.text = [NSString stringWithFormat:@"%.0fpt", self.settings.fontSize];
    CGFloat snappedPx = K93SnappedLineHeight(self.settings.fontSize, self.settings.lineHeight);
    self.lineHeightValueLabel.text = [NSString stringWithFormat:@"%.2fx (%.0fpx)", self.settings.lineHeight, snappedPx];
    self.marginValueLabel.text = [NSString stringWithFormat:@"%.0fpt", self.settings.marginHorizontal];
    if (self.paragraphSpacingValueLabel) {
        self.paragraphSpacingValueLabel.text = [NSString stringWithFormat:@"%.2fem", (double)self.settings.paragraphSpacing];
    }

    if (self.scanContrastValueLabel) {
        self.scanContrastValueLabel.text = [NSString stringWithFormat:@"%.2fx", (double)self.settings.scanContrast];
    }
    if (self.scanWhiteClipValueLabel) {
        if (self.settings.scanWhiteClip >= 255) {
            self.scanWhiteClipValueLabel.text = @"Off";
        } else {
            self.scanWhiteClipValueLabel.text = [NSString stringWithFormat:@"%ld", (long)self.settings.scanWhiteClip];
        }
    }
}

- (void)notifyChanged {
    if (self.onSettingsChanged) {
        self.onSettingsChanged([self.settings copy]);
    }
}

#pragma mark - Control Actions

- (void)tabChanged:(UISegmentedControl *)sender {
    BOOL showType = (sender.selectedSegmentIndex == 0);
    self.typeContainer.hidden = !showType;
    self.pageContainer.hidden = showType;
    self.scrollView.contentOffset = CGPointZero;
    [self layoutControls];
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
        NSString *chosen = self.fontFamilies[idx];
        [K93FontManager activateCustomFontFamily:chosen error:NULL];
        self.settings.fontFamily = chosen;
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

- (void)scanContrastChanged:(UISlider *)sender {
    CGFloat c = roundf(sender.value * 20.0f) / 20.0f;
    if (c < 1.0) c = 1.0;
    if (c > 2.0) c = 2.0;
    self.settings.scanContrast = c;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)scanWhiteClipChanged:(UISlider *)sender {
    NSInteger wc = (NSInteger)llroundf(sender.value);
    if (wc < 200) wc = 200;
    if (wc > 255) wc = 255;
    self.settings.scanWhiteClip = wc;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)inkBoldnessChanged:(UISegmentedControl *)sender {
    NSInteger idx = sender.selectedSegmentIndex;
    if (idx < 0 || idx > 2) idx = 0;
    self.settings.inkBoldness = (K93InkBoldnessMode)idx;
    [self notifyChanged];
}

- (void)resetStudyTapped {
    self.settings.scanContrast = 1.0;
    self.settings.scanWhiteClip = 255;
    self.settings.inkBoldness = K93InkBoldnessOff;
    self.scanContrastSlider.value = 1.0f;
    self.scanWhiteClipSlider.value = 255.0f;
    self.inkBoldnessControl.selectedSegmentIndex = 0;
    [self refreshValueLabels];
    if (self.onResetStudySettings) {
        self.onResetStudySettings();
    }
    [self notifyChanged];
}

- (void)marginPresetTapped:(UIButton *)sender {
    self.settings.marginHorizontal = (CGFloat)sender.tag;
    [self refreshValueLabels];
    [self applyCurrentThemeColors];
    [self notifyChanged];
}

- (void)columnsChanged:(UISegmentedControl *)sender {
    NSInteger idx = sender.selectedSegmentIndex;
    if (idx < 0 || idx > 2) idx = 0;
    self.settings.columnMode = (K93ColumnMode)idx;
    [self notifyChanged];
}

- (void)alignmentChanged:(UISegmentedControl *)sender {
    self.settings.textAlignment = (sender.selectedSegmentIndex == 1) ? K93TextAlignmentJustified : K93TextAlignmentLeft;
    [self notifyChanged];
}

- (void)paragraphSpacingChanged:(UISlider *)sender {
    CGFloat ps = roundf(sender.value * 20.0f) / 20.0f;
    if (ps < 0.0) ps = 0.0;
    if (ps > 1.2) ps = 1.2;
    self.settings.paragraphSpacing = ps;
    [self refreshValueLabels];
    [self notifyChanged];
}

- (void)firstLineIndentChanged:(UISegmentedControl *)sender {
    static const CGFloat kIndents[3] = { 0.0, 16.0, 24.0 };
    NSInteger idx = sender.selectedSegmentIndex;
    if (idx < 0 || idx > 2) idx = 0;
    self.settings.firstLineIndent = kIndents[idx];
    [self notifyChanged];
}

- (void)toggleHyphenationRow {
    [self.hyphenationSwitch setOn:!self.hyphenationSwitch.isOn animated:YES];
    [self hyphenationChanged:self.hyphenationSwitch];
}

- (void)hyphenationChanged:(UISwitch *)sender {
    self.settings.hyphenationEnabled = sender.isOn;
    [self notifyChanged];
}

- (void)toggleOverrideStylesRow {
    [self.overrideStylesSwitch setOn:!self.overrideStylesSwitch.isOn animated:YES];
    [self overrideStylesChanged:self.overrideStylesSwitch];
}

- (void)overrideStylesChanged:(UISwitch *)sender {
    self.settings.overridePublisherStyles = sender.isOn;
    [self notifyChanged];
}

- (void)tapProfileChanged:(UISegmentedControl *)sender {
    K93TapProfile profile = k93_tap_profile_normalize((int)sender.selectedSegmentIndex);
    _tapProfile = profile;
    [K93ReaderChrome setSavedTapProfile:profile];
    self.tapProfileDescLabel.text = [NSString stringWithUTF8String:k93_tap_profile_description(profile)];
    if (self.onTapProfileChanged) {
        self.onTapProfileChanged(profile);
    }
}

- (void)rightEdgeGestureChanged:(UISegmentedControl *)sender {
    K93RightEdgeGesture mode = k93_right_edge_gesture_normalize((int)sender.selectedSegmentIndex);
    _rightEdgeGesture = mode;
    [K93ReaderChrome setSavedRightEdgeGesture:mode];
    self.rightEdgeGestureDescLabel.text = [NSString stringWithUTF8String:k93_right_edge_gesture_description(mode)];
    if (self.onRightEdgeGestureChanged) {
        self.onRightEdgeGestureChanged(mode);
    }
}

- (void)toggleRememberRow {
    [self.rememberPerBookSwitch setOn:!self.rememberPerBookSwitch.isOn animated:YES];
    [self rememberPerBookChanged:self.rememberPerBookSwitch];
}

- (void)rememberPerBookChanged:(UISwitch *)sender {
    _rememberPerBook = sender.isOn;
    self.settings.rememberPerBook = sender.isOn;
    if (self.onRememberPerBookChanged) {
        self.onRememberPerBookChanged(sender.isOn);
    }
    [self notifyChanged];
}

- (void)pdfCropButtonTapped:(UIButton *)sender {
    self.settings.pdfCropMode = (K93PDFCropMode)sender.tag;
    self.settings.cropMode = sender.tag;
    [self.manualCropButton setTitle:@"Edit Manual Crop..." forState:UIControlStateNormal];
    [self applyCurrentThemeColors];
    [self notifyChanged];
}

- (void)manualCropTapped {
    void (^cb)(void) = [self.onRequestManualCrop copy];
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) {
            cb();
        }
    }];
}

- (void)articleFlowChanged:(UISegmentedControl *)sender {
    NSInteger idx = sender.selectedSegmentIndex;
    if (idx < 0 || idx > 2) idx = 0;
    self.settings.articleFlow = (K93ArticleFlowMode)idx;
    self.settings.twoPageSpread = (idx == K93ArticleFlowModeTwoColumn);
    [self notifyChanged];
}

- (void)toggleZoomLockRow {
    [self.zoomLockSwitch setOn:!self.zoomLockSwitch.isOn animated:YES];
    [self zoomLockChanged:self.zoomLockSwitch];
}

- (void)zoomLockChanged:(UISwitch *)sender {
    self.settings.zoomLock = sender.isOn;
    [self notifyChanged];
}

- (void)directionChanged:(UISegmentedControl *)sender {
    self.settings.readingDirection = (sender.selectedSegmentIndex == 1) ? K93ReadingDirectionRTL : K93ReadingDirectionLTR;
    [self notifyChanged];
}

- (void)toggleSpreadRow {
    [self.spreadSwitch setOn:!self.spreadSwitch.isOn animated:YES];
    [self spreadChanged:self.spreadSwitch];
}

- (void)spreadChanged:(UISwitch *)sender {
    self.settings.twoPageSpread = sender.isOn;
    [self notifyChanged];
}

- (void)toggleCBZAutoCropRow {
    [self.cbzAutoCropSwitch setOn:!self.cbzAutoCropSwitch.isOn animated:YES];
    [self cbzAutoCropChanged:self.cbzAutoCropSwitch];
}

- (void)cbzAutoCropChanged:(UISwitch *)sender {
    self.settings.pdfCropMode = sender.isOn ? K93PDFCropModeAutoCrop : K93PDFCropModeNone;
    [self notifyChanged];
}

- (void)toggleFooterRow {
    [self.footerSwitch setOn:!self.footerSwitch.isOn animated:YES];
    [self footerChanged:self.footerSwitch];
}

- (void)footerChanged:(UISwitch *)sender {
    self.settings.showFooter = sender.isOn;
    [self notifyChanged];
}

- (void)toggleProgressBarRow {
    [self.progressBarSwitch setOn:!self.progressBarSwitch.isOn animated:YES];
    [self progressBarChanged:self.progressBarSwitch];
}

- (void)progressBarChanged:(UISwitch *)sender {
    _showProgressBar = sender.isOn;
    if (self.onProgressBarChanged) {
        self.onProgressBarChanged(sender.isOn);
    }
}

@end
