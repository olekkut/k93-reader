#import "K93CustomizeSheetViewController.h"
#import "K93FontManager.h"
#import "K93ReaderChrome.h"
#import "K93PageStageController.h"
#import <math.h>

static const CGFloat kK93CustomizeMaxW     = 542.0;
static const CGFloat kK93CustomizeMaxH     = 520.0;
static const CGFloat kK93CustomizeHeaderH  = 48.0;
static const CGFloat kK93MinTouchTarget    = 44.0;

static UIFont *k93_custFontRegular(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue" size:size] ?: [UIFont systemFontOfSize:size];
}

static UIFont *k93_custFontMedium(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue-Medium" size:size] ?: [UIFont boldSystemFontOfSize:size];
}

static UIFont *k93_custFontBold(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue-Bold" size:size] ?: [UIFont boldSystemFontOfSize:size];
}

@interface K93CustomizeTouchSwitch : UISwitch
@end

@implementation K93CustomizeTouchSwitch
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    CGFloat dx = MIN(0.0, (CGRectGetWidth(self.bounds) - kK93MinTouchTarget) * 0.5);
    CGFloat dy = MIN(0.0, (CGRectGetHeight(self.bounds) - kK93MinTouchTarget) * 0.5);
    return CGRectContainsPoint(CGRectInset(self.bounds, dx, dy), point);
}
@end

@interface K93CustomizeSheetViewController ()
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, assign) K93SettingsPanelMode mode;

@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *doneButton;
@property (nonatomic, strong) UIView *headerDivider;

@property (nonatomic, strong) UIScrollView *scrollView;

/* 4 Grouped Cards */
@property (nonatomic, strong) UILabel *typographyHeader;
@property (nonatomic, strong) UIView *typographyCard;

@property (nonatomic, strong) UILabel *layoutHeader;
@property (nonatomic, strong) UIView *layoutCard;

@property (nonatomic, strong) UILabel *navigationHeader;
@property (nonatomic, strong) UIView *navigationCard;

@property (nonatomic, strong) UILabel *documentHeader;
@property (nonatomic, strong) UIView *documentCard;

/* Card 1: Typography */
@property (nonatomic, copy) NSArray<NSString *> *fontFamilies;
@property (nonatomic, strong) NSMutableArray<UIButton *> *fontButtons;
@property (nonatomic, strong) UILabel *fontSizeLabel;
@property (nonatomic, strong) UIButton *fontDecBtn;
@property (nonatomic, strong) UIButton *fontIncBtn;
@property (nonatomic, strong) UISlider *fontSizeSlider;
@property (nonatomic, strong) UILabel *lineSpacingLabel;
@property (nonatomic, strong) UISlider *lineSpacingSlider;
@property (nonatomic, strong) NSMutableArray<UIButton *> *marginButtons;
@property (nonatomic, strong) UILabel *paraSpacingLabel;
@property (nonatomic, strong) UISlider *paraSpacingSlider;
@property (nonatomic, strong) UISegmentedControl *indentControl;
@property (nonatomic, strong) UISegmentedControl *alignmentControl;
@property (nonatomic, strong) UILabel *overrideLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *overrideSwitch;
@property (nonatomic, strong) UILabel *rememberLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *rememberSwitch;

/* Card 2: Layout & Motion */
@property (nonatomic, strong) UISegmentedControl *turnModeControl;
@property (nonatomic, strong) UISegmentedControl *columnsControl;
@property (nonatomic, strong) UILabel *hyphenationLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *hyphenationSwitch;
@property (nonatomic, strong) UISegmentedControl *directionControl;
@property (nonatomic, strong) UILabel *zoomLockLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *zoomLockSwitch;
@property (nonatomic, strong) UILabel *spreadLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *spreadSwitch;
@property (nonatomic, strong) UILabel *cbzAutoCropLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *cbzAutoCropSwitch;

/* Card 3: Navigation & Chrome */
@property (nonatomic, strong) UISegmentedControl *tapProfileControl;
@property (nonatomic, strong) UILabel *tapProfileDescLabel;
@property (nonatomic, strong) UISegmentedControl *rightEdgeControl;
@property (nonatomic, strong) UILabel *rightEdgeDescLabel;
@property (nonatomic, strong) UILabel *footerSwitchLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *footerSwitch;
@property (nonatomic, strong) UILabel *progressTrackLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *progressTrackSwitch;

/* Card 4: Document Tools (PDF/DjVu) */
@property (nonatomic, strong) NSMutableArray<UIButton *> *pdfCropButtons;
@property (nonatomic, strong) UIButton *manualCropButton;
@property (nonatomic, strong) UISegmentedControl *articleFlowControl;
@property (nonatomic, strong) UILabel *scanContrastLabel;
@property (nonatomic, strong) UISlider *scanContrastSlider;
@property (nonatomic, strong) UILabel *scanWhiteClipLabel;
@property (nonatomic, strong) UISlider *scanWhiteClipSlider;
@property (nonatomic, strong) UISegmentedControl *inkBoldnessControl;
@property (nonatomic, strong) UILabel *darkInvertLabel;
@property (nonatomic, strong) K93CustomizeTouchSwitch *darkInvertSwitch;
@property (nonatomic, strong) UIButton *resetScanButton;

@property (nonatomic, strong) NSMutableArray<UILabel *> *fieldCaptionLabels;
@property (nonatomic, strong) NSMutableArray<UIView *> *rowDividers;
@property (nonatomic, assign) BOOL didAutoScrollToDocTools;
@end

@implementation K93CustomizeSheetViewController

- (instancetype)initWithSettings:(K93BookSettings *)settings
                            mode:(K93SettingsPanelMode)mode {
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
        _pageTurnMode = [K93PageStageController savedPageTurnMode];
        _showProgressBar = YES;
        _rememberPerBook = _settings.rememberPerBook;
        _tapProfile = [K93ReaderChrome savedTapProfile];
        _rightEdgeGesture = [K93ReaderChrome savedRightEdgeGesture];
        _fontButtons = [NSMutableArray array];
        _marginButtons = [NSMutableArray array];
        _pdfCropButtons = [NSMutableArray array];
        _fieldCaptionLabels = [NSMutableArray array];
        _rowDividers = [NSMutableArray array];
        [self loadFontFamilies];
    }
    return self;
}

- (void)loadFontFamilies {
    NSArray<NSString *> *bundled = [K93FontManager bundledFontFamilies] ?: @[];
    NSArray<NSString *> *custom = [K93FontManager customFontFamilies] ?: @[];
    NSArray<NSString *> *system = [K93FontManager systemFontFamilies] ?: @[];
    NSMutableArray<NSString *> *ordered = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSArray<NSString *> *grp in @[bundled, custom, system]) {
        for (NSString *f in grp) {
            if (f.length > 0 && ![seen containsObject:f]) {
                [ordered addObject:f];
                [seen addObject:f];
            }
        }
    }
    if (ordered.count == 0) {
        ordered = [[K93FontManager availableFontFamilies] mutableCopy] ?: [NSMutableArray array];
    }
    self.fontFamilies = [ordered copy];
}

- (BOOL)usesPopoverGlassStyle {
    return NO; /* Sheet card 9-slice specular glass */
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    CGFloat cardW = floor(MIN(kK93CustomizeMaxW, MAX(300.0, w - 32.0)));
    CGFloat availH = MAX(280.0, h - 56.0 - keyboardOverlap);
    CGFloat cardH = floor(MIN(kK93CustomizeMaxH, availH));
    CGFloat x = floor((w - cardW) * 0.5);
    CGFloat y = floor((h - keyboardOverlap - cardH) * 0.5);
    if (y < 28.0) y = 28.0;
    return CGRectMake(x, y, cardW, cardH);
}

#pragma mark - Helpers

- (UILabel *)makeSectionHeaderWithTitle:(NSString *)title {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = title;
    lbl.font = k93_custFontBold(13.0);
    [self.scrollView addSubview:lbl];
    return lbl;
}

- (UIView *)makeGroupedCard {
    UIView *card = [[UIView alloc] initWithFrame:CGRectZero];
    card.layer.cornerRadius = 12.0;
    card.layer.borderWidth = 1.0;
    card.clipsToBounds = YES;
    [self.scrollView addSubview:card];
    return card;
}

- (UILabel *)makeCaptionIn:(UIView *)parent text:(NSString *)text {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = text;
    lbl.font = k93_custFontMedium(13.0);
    [parent addSubview:lbl];
    [self.fieldCaptionLabels addObject:lbl];
    return lbl;
}

- (UIView *)makeDividerIn:(UIView *)parent {
    UIView *div = [[UIView alloc] initWithFrame:CGRectZero];
    [parent addSubview:div];
    [self.rowDividers addObject:div];
    return div;
}

- (UIButton *)makeChipButtonWithTitle:(NSString *)title tag:(NSInteger)tag action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.tag = tag;
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = k93_custFontMedium(13.0);
    btn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    btn.contentEdgeInsets = UIEdgeInsetsMake(0.0, 8.0, 0.0, 8.0);
    btn.layer.cornerRadius = 8.0;
    btn.layer.borderWidth = 1.0;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

#pragma mark - View Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];

    UIView *card = self.cardContainerView;

    /* Sticky 48px Header (< Back | Customize | Done) */
    self.headerView = [[UIView alloc] initWithFrame:CGRectZero];
    [card addSubview:self.headerView];

    self.backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.backButton setTitle:@"< Back" forState:UIControlStateNormal];
    self.backButton.titleLabel.font = k93_custFontMedium(14.0);
    self.backButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [self.backButton addTarget:self action:@selector(handleBackTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.backButton];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.text = @"Customize";
    self.titleLabel.font = k93_custFontBold(16.0);
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    [self.headerView addSubview:self.titleLabel];

    self.doneButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.doneButton setTitle:@"Done" forState:UIControlStateNormal];
    self.doneButton.titleLabel.font = k93_custFontBold(14.0);
    self.doneButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    [self.doneButton addTarget:self action:@selector(handleDoneTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.doneButton];

    self.headerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [card addSubview:self.headerDivider];

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.showsVerticalScrollIndicator = YES;
    [card addSubview:self.scrollView];

    [self buildTypographyCard];
    [self buildLayoutMotionCard];
    [self buildNavigationChromeCard];
    [self buildDocumentToolsCard];

    [self applyTheme:self.theme];
    [self refreshDynamicValues];
}

- (void)buildTypographyCard {
    if (self.mode != K93SettingsPanelModeText) return;

    self.typographyHeader = [self makeSectionHeaderWithTitle:@"Typography"];
    self.typographyCard = [self makeGroupedCard];
    UIView *c = self.typographyCard;

    /* 2-row+ wrapping font chip grid (fixes IMG_0109-IMG_0110 clipping) */
    [self makeCaptionIn:c text:@"Typeface"];
    for (NSUInteger i = 0; i < self.fontFamilies.count; i++) {
        NSString *fam = self.fontFamilies[i];
        NSString *name = [K93FontManager displayNameForFontFamily:fam];
        UIButton *btn = [self makeChipButtonWithTitle:name tag:(NSInteger)i action:@selector(handleFontChipTapped:)];
        btn.titleLabel.font = [K93FontManager uiFontForFamily:fam size:13.5 bold:NO italic:NO];
        [c addSubview:btn];
        [self.fontButtons addObject:btn];
    }

    /* Text Size */
    self.fontSizeLabel = [self makeCaptionIn:c text:@"Text Size"];
    self.fontDecBtn = [self makeChipButtonWithTitle:@"A-" tag:0 action:@selector(handleFontDec)];
    self.fontIncBtn = [self makeChipButtonWithTitle:@"A+" tag:1 action:@selector(handleFontInc)];
    [c addSubview:self.fontDecBtn];
    [c addSubview:self.fontIncBtn];

    self.fontSizeSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.fontSizeSlider.minimumValue = 12.0f;
    self.fontSizeSlider.maximumValue = 34.0f;
    self.fontSizeSlider.value = (float)self.settings.fontSize;
    [self.fontSizeSlider addTarget:self action:@selector(handleFontSizeSlider:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.fontSizeSlider];

    /* Line Spacing */
    self.lineSpacingLabel = [self makeCaptionIn:c text:@"Line Spacing"];
    self.lineSpacingSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.lineSpacingSlider.minimumValue = 1.10f;
    self.lineSpacingSlider.maximumValue = 1.80f;
    self.lineSpacingSlider.value = (float)self.settings.lineHeight;
    [self.lineSpacingSlider addTarget:self action:@selector(handleLineSpacingSlider:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.lineSpacingSlider];

    /* Margins */
    [self makeCaptionIn:c text:@"Margins"];
    NSArray<NSString *> *mTitles = @[@"Narrow", @"Medium", @"Wide"];
    const NSInteger mVals[3] = { 48, 72, 96 };
    for (NSUInteger i = 0; i < 3; i++) {
        UIButton *btn = [self makeChipButtonWithTitle:mTitles[i] tag:mVals[i] action:@selector(handleMarginTapped:)];
        [c addSubview:btn];
        [self.marginButtons addObject:btn];
    }

    /* Paragraph Spacing */
    self.paraSpacingLabel = [self makeCaptionIn:c text:@"Paragraph Spacing"];
    self.paraSpacingSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.paraSpacingSlider.minimumValue = 0.0f;
    self.paraSpacingSlider.maximumValue = 1.2f;
    self.paraSpacingSlider.value = (float)self.settings.paragraphSpacing;
    [self.paraSpacingSlider addTarget:self action:@selector(handleParaSpacingSlider:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.paraSpacingSlider];

    /* First-Line Indent & Alignment */
    [self makeCaptionIn:c text:@"First-Line Indent"];
    self.indentControl = [[UISegmentedControl alloc] initWithItems:@[@"0 pt", @"16 pt", @"24 pt"]];
    NSInteger indIdx = (self.settings.firstLineIndent >= 20.0) ? 2 : ((self.settings.firstLineIndent >= 8.0) ? 1 : 0);
    self.indentControl.selectedSegmentIndex = indIdx;
    [self.indentControl addTarget:self action:@selector(handleIndentChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.indentControl];

    [self makeCaptionIn:c text:@"Alignment"];
    self.alignmentControl = [[UISegmentedControl alloc] initWithItems:@[@"Left", @"Justified"]];
    self.alignmentControl.selectedSegmentIndex = (self.settings.textAlignment == K93TextAlignmentJustified) ? 1 : 0;
    [self.alignmentControl addTarget:self action:@selector(handleAlignmentChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.alignmentControl];

    /* Override Publisher Styles (Bold/Style Uniformity) */
    self.overrideLabel = [self makeCaptionIn:c text:@"Override Publisher Styles"];
    self.overrideLabel.font = k93_custFontRegular(14.0);
    self.overrideSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
    self.overrideSwitch.on = self.settings.overridePublisherStyles;
    [self.overrideSwitch addTarget:self action:@selector(handleOverrideChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.overrideSwitch];

    /* Remember Per-Book */
    self.rememberLabel = [self makeCaptionIn:c text:@"Remember Per-Book"];
    self.rememberLabel.font = k93_custFontRegular(14.0);
    self.rememberSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
    self.rememberSwitch.on = self.rememberPerBook;
    [self.rememberSwitch addTarget:self action:@selector(handleRememberChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.rememberSwitch];
}

- (void)buildLayoutMotionCard {
    self.layoutHeader = [self makeSectionHeaderWithTitle:@"Layout & Motion"];
    self.layoutCard = [self makeGroupedCard];
    UIView *c = self.layoutCard;

    [self makeCaptionIn:c text:@"Page Turn Mode"];
    self.turnModeControl = [[UISegmentedControl alloc] initWithItems:@[@"Instant", @"Slide", @"Scroll"]];
    self.turnModeControl.selectedSegmentIndex = (NSInteger)k93_page_turn_mode_normalize((int32_t)self.pageTurnMode);
    [self.turnModeControl addTarget:self action:@selector(handleTurnModeChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.turnModeControl];

    if (self.mode == K93SettingsPanelModeText) {
        [self makeCaptionIn:c text:@"Landscape Columns"];
        self.columnsControl = [[UISegmentedControl alloc] initWithItems:@[@"Auto", @"1 Column", @"2 Columns"]];
        NSInteger cSel = (NSInteger)self.settings.columnMode;
        if (cSel < 0 || cSel > 2) cSel = 0;
        self.columnsControl.selectedSegmentIndex = cSel;
        [self.columnsControl addTarget:self action:@selector(handleColumnsChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.columnsControl];

        self.hyphenationLabel = [self makeCaptionIn:c text:@"CoreText Hyphenation"];
        self.hyphenationLabel.font = k93_custFontRegular(14.0);
        self.hyphenationSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
        self.hyphenationSwitch.on = self.settings.hyphenationEnabled;
        [self.hyphenationSwitch addTarget:self action:@selector(handleHyphenationChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.hyphenationSwitch];
    } else if (self.mode == K93SettingsPanelModePDF) {
        [self makeCaptionIn:c text:@"Flow Direction"];
        self.directionControl = [[UISegmentedControl alloc] initWithItems:@[@"Left to Right", @"Right to Left"]];
        self.directionControl.selectedSegmentIndex = (self.settings.readingDirection == K93ReadingDirectionRTL) ? 1 : 0;
        [self.directionControl addTarget:self action:@selector(handleDirectionChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.directionControl];

        self.zoomLockLabel = [self makeCaptionIn:c text:@"Zoom Lock (Disable Swipe)"];
        self.zoomLockLabel.font = k93_custFontRegular(14.0);
        self.zoomLockSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
        self.zoomLockSwitch.on = self.settings.zoomLock;
        [self.zoomLockSwitch addTarget:self action:@selector(handleZoomLockChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.zoomLockSwitch];
    } else {
        [self makeCaptionIn:c text:@"Reading Direction"];
        self.directionControl = [[UISegmentedControl alloc] initWithItems:@[@"Left to Right", @"Manga (RTL)"]];
        self.directionControl.selectedSegmentIndex = (self.settings.readingDirection == K93ReadingDirectionRTL) ? 1 : 0;
        [self.directionControl addTarget:self action:@selector(handleDirectionChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.directionControl];

        self.spreadLabel = [self makeCaptionIn:c text:@"Landscape 2-Page Spread"];
        self.spreadLabel.font = k93_custFontRegular(14.0);
        self.spreadSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
        self.spreadSwitch.on = self.settings.twoPageSpread;
        [self.spreadSwitch addTarget:self action:@selector(handleSpreadChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.spreadSwitch];

        self.cbzAutoCropLabel = [self makeCaptionIn:c text:@"Auto-Crop Comic Margins"];
        self.cbzAutoCropLabel.font = k93_custFontRegular(14.0);
        self.cbzAutoCropSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
        self.cbzAutoCropSwitch.on = (self.settings.pdfCropMode == K93PDFCropModeAutoCrop);
        [self.cbzAutoCropSwitch addTarget:self action:@selector(handleCBZAutoCropChanged:) forControlEvents:UIControlEventValueChanged];
        [c addSubview:self.cbzAutoCropSwitch];
    }
}

- (void)buildNavigationChromeCard {
    self.navigationHeader = [self makeSectionHeaderWithTitle:@"Navigation & Chrome"];
    self.navigationCard = [self makeGroupedCard];
    UIView *c = self.navigationCard;

    [self makeCaptionIn:c text:@"Tap Zones"];
    NSMutableArray<NSString *> *tapTitles = [NSMutableArray arrayWithCapacity:K93TapProfileCount];
    for (int i = 0; i < (int)K93TapProfileCount; i++) {
        [tapTitles addObject:[NSString stringWithUTF8String:k93_tap_profile_short_name((K93TapProfile)i)]];
    }
    self.tapProfileControl = [[UISegmentedControl alloc] initWithItems:tapTitles];
    [self.tapProfileControl setTitleTextAttributes:@{ NSFontAttributeName: k93_custFontMedium(12.0) }
                                          forState:UIControlStateNormal];
    self.tapProfileControl.selectedSegmentIndex = (NSInteger)k93_tap_profile_normalize((int)self.tapProfile);
    [self.tapProfileControl addTarget:self action:@selector(handleTapProfileChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.tapProfileControl];

    self.tapProfileDescLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.tapProfileDescLabel.font = k93_custFontRegular(11.5);
    self.tapProfileDescLabel.numberOfLines = 2;
    self.tapProfileDescLabel.text = [NSString stringWithUTF8String:k93_tap_profile_description(self.tapProfile)];
    [c addSubview:self.tapProfileDescLabel];

    [self makeCaptionIn:c text:@"Right-Edge Gesture"];
    NSMutableArray<NSString *> *edgeTitles = [NSMutableArray arrayWithCapacity:K93RightEdgeGestureCount];
    for (int i = 0; i < (int)K93RightEdgeGestureCount; i++) {
        [edgeTitles addObject:[NSString stringWithUTF8String:k93_right_edge_gesture_name((K93RightEdgeGesture)i)]];
    }
    self.rightEdgeControl = [[UISegmentedControl alloc] initWithItems:edgeTitles];
    [self.rightEdgeControl setTitleTextAttributes:@{ NSFontAttributeName: k93_custFontMedium(12.0) }
                                         forState:UIControlStateNormal];
    self.rightEdgeControl.selectedSegmentIndex = (NSInteger)k93_right_edge_gesture_normalize((int)self.rightEdgeGesture);
    [self.rightEdgeControl addTarget:self action:@selector(handleRightEdgeChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.rightEdgeControl];

    self.rightEdgeDescLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.rightEdgeDescLabel.font = k93_custFontRegular(11.5);
    self.rightEdgeDescLabel.numberOfLines = 2;
    self.rightEdgeDescLabel.text = [NSString stringWithUTF8String:k93_right_edge_gesture_description(self.rightEdgeGesture)];
    [c addSubview:self.rightEdgeDescLabel];

    self.footerSwitchLabel = [self makeCaptionIn:c text:@"Show Reading Footer"];
    self.footerSwitchLabel.font = k93_custFontRegular(14.0);
    self.footerSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
    self.footerSwitch.on = self.settings.showFooter;
    [self.footerSwitch addTarget:self action:@selector(handleFooterSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.footerSwitch];

    self.progressTrackLabel = [self makeCaptionIn:c text:@"Chapter Progress Track"];
    self.progressTrackLabel.font = k93_custFontRegular(14.0);
    self.progressTrackSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
    self.progressTrackSwitch.on = self.showProgressBar;
    [self.progressTrackSwitch addTarget:self action:@selector(handleProgressTrackChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.progressTrackSwitch];
}

- (void)buildDocumentToolsCard {
    if (self.mode != K93SettingsPanelModePDF) return;

    self.documentHeader = [self makeSectionHeaderWithTitle:@"Document Tools (PDF / DjVu)"];
    self.documentCard = [self makeGroupedCard];
    UIView *c = self.documentCard;

    [self makeCaptionIn:c text:@"Page Fit & Crop"];
    NSArray<NSString *> *titles = @[@"Fit Page", @"Fit Width", @"Auto Crop", @"Odd / Even"];
    const NSInteger vals[4] = {
        K93PDFCropModeFitPage,
        K93PDFCropModeFitWidth,
        K93PDFCropModeAutoCrop,
        K93PDFCropModeAutoCropOddEven
    };
    for (NSUInteger i = 0; i < 4; i++) {
        UIButton *btn = [self makeChipButtonWithTitle:titles[i] tag:vals[i] action:@selector(handlePDFCropTapped:)];
        [c addSubview:btn];
        [self.pdfCropButtons addObject:btn];
    }

    self.manualCropButton = [self makeChipButtonWithTitle:@"Edit Manual Crop..." tag:0 action:@selector(handleManualCropTapped)];
    self.manualCropButton.titleLabel.font = k93_custFontBold(13.5);
    [c addSubview:self.manualCropButton];

    [self makeCaptionIn:c text:@"Article Flow"];
    self.articleFlowControl = [[UISegmentedControl alloc] initWithItems:@[@"Off", @"2-Col", @"Quad"]];
    NSInteger af = (NSInteger)self.settings.articleFlow;
    if (af < 0 || af > 2) af = 0;
    self.articleFlowControl.selectedSegmentIndex = af;
    [self.articleFlowControl addTarget:self action:@selector(handleArticleFlowChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.articleFlowControl];

    self.scanContrastLabel = [self makeCaptionIn:c text:@"Scan Contrast"];
    self.scanContrastSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.scanContrastSlider.minimumValue = 1.0f;
    self.scanContrastSlider.maximumValue = 2.0f;
    self.scanContrastSlider.value = (float)self.settings.scanContrast;
    self.scanContrastSlider.continuous = NO;
    [self.scanContrastSlider addTarget:self action:@selector(handleScanContrastChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.scanContrastSlider];

    self.scanWhiteClipLabel = [self makeCaptionIn:c text:@"White-Clip Dewatermark"];
    self.scanWhiteClipSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.scanWhiteClipSlider.minimumValue = 200.0f;
    self.scanWhiteClipSlider.maximumValue = 255.0f;
    self.scanWhiteClipSlider.value = (float)self.settings.scanWhiteClip;
    self.scanWhiteClipSlider.continuous = NO;
    [self.scanWhiteClipSlider addTarget:self action:@selector(handleScanWhiteClipChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.scanWhiteClipSlider];

    [self makeCaptionIn:c text:@"Ink Boldness"];
    self.inkBoldnessControl = [[UISegmentedControl alloc] initWithItems:@[@"Off", @"Light", @"Strong"]];
    NSInteger ib = (NSInteger)self.settings.inkBoldness;
    if (ib < 0 || ib > 2) ib = 0;
    self.inkBoldnessControl.selectedSegmentIndex = ib;
    [self.inkBoldnessControl addTarget:self action:@selector(handleInkBoldnessChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.inkBoldnessControl];

    self.darkInvertLabel = [self makeCaptionIn:c text:@"Dark-Mode Scan Invert"];
    self.darkInvertLabel.font = k93_custFontRegular(14.0);
    self.darkInvertSwitch = [[K93CustomizeTouchSwitch alloc] initWithFrame:CGRectZero];
    self.darkInvertSwitch.on = [K93Theme themeForMode:self.settings.themeMode].isDark;
    [self.darkInvertSwitch addTarget:self action:@selector(handleDarkInvertChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:self.darkInvertSwitch];

    self.resetScanButton = [self makeChipButtonWithTitle:@"Reset Scan Enhancements" tag:0 action:@selector(handleResetScanTapped)];
    [c addSubview:self.resetScanButton];
}

#pragma mark - Layout (Strict Integer Snapping)

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutSheetContent];

    if (self.scrollToDocumentToolsOnAppear && !self.didAutoScrollToDocTools && self.documentHeader) {
        self.didAutoScrollToDocTools = YES;
        CGFloat maxOff = MAX(0.0, self.scrollView.contentSize.height - CGRectGetHeight(self.scrollView.bounds));
        CGFloat targetY = MIN(maxOff, MAX(0.0, CGRectGetMinY(self.documentHeader.frame) - 8.0));
        self.scrollView.contentOffset = CGPointMake(0.0, targetY);
    }
}

- (void)layoutSheetContent {
    CGFloat cw = CGRectGetWidth(self.cardContainerView.bounds);
    CGFloat ch = CGRectGetHeight(self.cardContainerView.bounds);
    if (cw < 100.0 || ch < 100.0) return;

    self.headerView.frame = CGRectMake(0.0, 0.0, cw, kK93CustomizeHeaderH);
    self.backButton.frame = CGRectMake(14.0, 2.0, 88.0, 44.0);
    self.doneButton.frame = CGRectMake(cw - 88.0 - 14.0, 2.0, 88.0, 44.0);
    self.titleLabel.frame = CGRectMake(106.0, 0.0, MAX(80.0, cw - 212.0), kK93CustomizeHeaderH);
    self.headerDivider.frame = CGRectMake(0.0, kK93CustomizeHeaderH, cw, 1.0);

    CGFloat scrollY = kK93CustomizeHeaderH + 1.0;
    self.scrollView.frame = CGRectMake(0.0, scrollY, cw, MAX(60.0, ch - scrollY));

    CGFloat pad = 16.0;
    CGFloat cardW = floor(cw - pad * 2.0);
    CGFloat innerPad = 14.0;
    CGFloat iw = floor(cardW - innerPad * 2.0);
    CGFloat y = 14.0;

    /* Card 1: Typography */
    if (self.typographyCard) {
        self.typographyHeader.frame = CGRectMake(pad + 4.0, y, cardW - 8.0, 20.0);
        y += 24.0;

        CGFloat cy = 12.0;
        /* Typeface header caption is first label in typographyCard */
        UILabel *tfCap = [self firstCaptionWithText:@"Typeface" inView:self.typographyCard];
        tfCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;

        /* 3-column wrapping grid: zero right-edge clipping */
        NSInteger cols = 3;
        CGFloat chipGap = 8.0;
        CGFloat chipW = floor((iw - chipGap * (CGFloat)(cols - 1)) / (CGFloat)cols);
        CGFloat chipH = 38.0;
        for (NSUInteger i = 0; i < self.fontButtons.count; i++) {
            NSInteger row = (NSInteger)(i / (NSUInteger)cols);
            NSInteger col = (NSInteger)(i % (NSUInteger)cols);
            CGFloat fx = innerPad + (CGFloat)col * (chipW + chipGap);
            CGFloat fy = cy + (CGFloat)row * (chipH + chipGap);
            self.fontButtons[i].frame = CGRectMake(fx, fy, chipW, chipH);
        }
        NSInteger fontRows = (NSInteger)((self.fontButtons.count + (NSUInteger)cols - 1) / (NSUInteger)cols);
        if (fontRows > 0) {
            cy += (CGFloat)fontRows * chipH + (CGFloat)(fontRows - 1) * chipGap + 14.0;
        }

        /* Text Size */
        self.fontSizeLabel.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;
        self.fontDecBtn.frame = CGRectMake(innerPad, cy, 56.0, 40.0);
        self.fontIncBtn.frame = CGRectMake(innerPad + iw - 56.0, cy, 56.0, 40.0);
        self.fontSizeSlider.frame = CGRectMake(innerPad + 66.0, cy + 4.0, MAX(60.0, iw - 132.0), 32.0);
        cy += 50.0;

        /* Line Spacing */
        self.lineSpacingLabel.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 22.0;
        self.lineSpacingSlider.frame = CGRectMake(innerPad, cy, iw, 32.0);
        cy += 42.0;

        /* Margins */
        UILabel *mCap = [self firstCaptionWithText:@"Margins" inView:self.typographyCard];
        mCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;
        CGFloat mW = floor((iw - 16.0) / 3.0);
        for (NSUInteger i = 0; i < self.marginButtons.count; i++) {
            self.marginButtons[i].frame = CGRectMake(innerPad + (CGFloat)i * (mW + 8.0), cy, mW, 38.0);
        }
        cy += 48.0;

        /* Paragraph Spacing */
        self.paraSpacingLabel.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 22.0;
        self.paraSpacingSlider.frame = CGRectMake(innerPad, cy, iw, 32.0);
        cy += 42.0;

        /* First-Line Indent + Alignment side-by-side */
        CGFloat halfW = floor((iw - 12.0) * 0.5);
        UILabel *indCap = [self firstCaptionWithText:@"First-Line Indent" inView:self.typographyCard];
        UILabel *alnCap = [self firstCaptionWithText:@"Alignment" inView:self.typographyCard];
        indCap.frame = CGRectMake(innerPad, cy, halfW, 18.0);
        alnCap.frame = CGRectMake(innerPad + halfW + 12.0, cy, halfW, 18.0);
        cy += 24.0;
        self.indentControl.frame = CGRectMake(innerPad, cy, halfW, 34.0);
        self.alignmentControl.frame = CGRectMake(innerPad + halfW + 12.0, cy, halfW, 34.0);
        cy += 46.0;

        /* Switches */
        cy = [self layoutSwitchRowWithLabel:self.overrideLabel sw:self.overrideSwitch inWidth:iw pad:innerPad y:cy];
        cy = [self layoutSwitchRowWithLabel:self.rememberLabel sw:self.rememberSwitch inWidth:iw pad:innerPad y:cy];

        self.typographyCard.frame = CGRectMake(pad, y, cardW, cy + 8.0);
        y += cy + 22.0;
    }

    /* Card 2: Layout & Motion */
    {
        self.layoutHeader.frame = CGRectMake(pad + 4.0, y, cardW - 8.0, 20.0);
        y += 24.0;
        CGFloat cy = 12.0;

        UILabel *tmCap = [self firstCaptionWithText:@"Page Turn Mode" inView:self.layoutCard];
        tmCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;
        self.turnModeControl.frame = CGRectMake(innerPad, cy, iw, 34.0);
        cy += 46.0;

        if (self.mode == K93SettingsPanelModeText) {
            UILabel *colCap = [self firstCaptionWithText:@"Landscape Columns" inView:self.layoutCard];
            colCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
            cy += 24.0;
            self.columnsControl.frame = CGRectMake(innerPad, cy, iw, 34.0);
            cy += 46.0;
            cy = [self layoutSwitchRowWithLabel:self.hyphenationLabel sw:self.hyphenationSwitch inWidth:iw pad:innerPad y:cy];
        } else if (self.mode == K93SettingsPanelModePDF) {
            UILabel *dirCap = [self firstCaptionWithText:@"Flow Direction" inView:self.layoutCard];
            dirCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
            cy += 24.0;
            self.directionControl.frame = CGRectMake(innerPad, cy, iw, 34.0);
            cy += 46.0;
            cy = [self layoutSwitchRowWithLabel:self.zoomLockLabel sw:self.zoomLockSwitch inWidth:iw pad:innerPad y:cy];
        } else {
            UILabel *dirCap = [self firstCaptionWithText:@"Reading Direction" inView:self.layoutCard];
            dirCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
            cy += 24.0;
            self.directionControl.frame = CGRectMake(innerPad, cy, iw, 34.0);
            cy += 46.0;
            cy = [self layoutSwitchRowWithLabel:self.spreadLabel sw:self.spreadSwitch inWidth:iw pad:innerPad y:cy];
            cy = [self layoutSwitchRowWithLabel:self.cbzAutoCropLabel sw:self.cbzAutoCropSwitch inWidth:iw pad:innerPad y:cy];
        }

        self.layoutCard.frame = CGRectMake(pad, y, cardW, cy + 8.0);
        y += cy + 22.0;
    }

    /* Card 3: Navigation & Chrome */
    {
        self.navigationHeader.frame = CGRectMake(pad + 4.0, y, cardW - 8.0, 20.0);
        y += 24.0;
        CGFloat cy = 12.0;

        UILabel *tapCap = [self firstCaptionWithText:@"Tap Zones" inView:self.navigationCard];
        tapCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;
        self.tapProfileControl.frame = CGRectMake(innerPad, cy, iw, 34.0);
        cy += 38.0;
        self.tapProfileDescLabel.frame = CGRectMake(innerPad, cy, iw, 28.0);
        cy += 36.0;

        UILabel *reCap = [self firstCaptionWithText:@"Right-Edge Gesture" inView:self.navigationCard];
        reCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;
        self.rightEdgeControl.frame = CGRectMake(innerPad, cy, iw, 34.0);
        cy += 38.0;
        self.rightEdgeDescLabel.frame = CGRectMake(innerPad, cy, iw, 28.0);
        cy += 36.0;

        cy = [self layoutSwitchRowWithLabel:self.footerSwitchLabel sw:self.footerSwitch inWidth:iw pad:innerPad y:cy];
        cy = [self layoutSwitchRowWithLabel:self.progressTrackLabel sw:self.progressTrackSwitch inWidth:iw pad:innerPad y:cy];

        self.navigationCard.frame = CGRectMake(pad, y, cardW, cy + 8.0);
        y += cy + 22.0;
    }

    /* Card 4: Document Tools (PDF / DjVu) */
    if (self.documentCard) {
        self.documentHeader.frame = CGRectMake(pad + 4.0, y, cardW - 8.0, 20.0);
        y += 24.0;
        CGFloat cy = 12.0;

        UILabel *fcCap = [self firstCaptionWithText:@"Page Fit & Crop" inView:self.documentCard];
        fcCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;
        CGFloat cropW = floor((iw - 24.0) / 4.0);
        for (NSUInteger i = 0; i < self.pdfCropButtons.count; i++) {
            self.pdfCropButtons[i].frame = CGRectMake(innerPad + (CGFloat)i * (cropW + 8.0), cy, cropW, 38.0);
        }
        cy += 46.0;
        self.manualCropButton.frame = CGRectMake(innerPad, cy, iw, 42.0);
        cy += 52.0;

        UILabel *afCap = [self firstCaptionWithText:@"Article Flow" inView:self.documentCard];
        afCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;
        self.articleFlowControl.frame = CGRectMake(innerPad, cy, iw, 34.0);
        cy += 46.0;

        self.scanContrastLabel.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 22.0;
        self.scanContrastSlider.frame = CGRectMake(innerPad, cy, iw, 32.0);
        cy += 40.0;

        self.scanWhiteClipLabel.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 22.0;
        self.scanWhiteClipSlider.frame = CGRectMake(innerPad, cy, iw, 32.0);
        cy += 42.0;

        UILabel *ibCap = [self firstCaptionWithText:@"Ink Boldness" inView:self.documentCard];
        ibCap.frame = CGRectMake(innerPad, cy, iw, 18.0);
        cy += 24.0;
        self.inkBoldnessControl.frame = CGRectMake(innerPad, cy, iw, 34.0);
        cy += 46.0;

        cy = [self layoutSwitchRowWithLabel:self.darkInvertLabel sw:self.darkInvertSwitch inWidth:iw pad:innerPad y:cy];
        cy += 6.0;

        self.resetScanButton.frame = CGRectMake(innerPad, cy, iw, 42.0);
        cy += 50.0;

        self.documentCard.frame = CGRectMake(pad, y, cardW, cy + 8.0);
        y += cy + 24.0;
    }

    self.scrollView.contentSize = CGSizeMake(cw, y);
}

- (CGFloat)layoutSwitchRowWithLabel:(UILabel *)label
                                 sw:(UISwitch *)sw
                            inWidth:(CGFloat)iw
                                pad:(CGFloat)pad
                                  y:(CGFloat)y {
    if (!label || !sw) return y;
    CGFloat rowH = 44.0;
    CGSize swSz = sw.intrinsicContentSize;
    if (swSz.width < 40.0) swSz = CGSizeMake(51.0, 31.0);
    label.frame = CGRectMake(pad, y, MAX(120.0, iw - swSz.width - 12.0), rowH);
    sw.frame = CGRectMake(floor(pad + iw - swSz.width), floor(y + (rowH - swSz.height) * 0.5), swSz.width, swSz.height);
    return y + rowH;
}

- (nullable UILabel *)firstCaptionWithText:(NSString *)prefix inView:(UIView *)container {
    for (UILabel *lbl in self.fieldCaptionLabels) {
        if (lbl.superview == container && [lbl.text hasPrefix:prefix]) {
            return lbl;
        }
    }
    return nil;
}

#pragma mark - Theme & Value Styling

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    if (!theme) return;

    self.titleLabel.textColor = theme.primaryOnGlassColor;
    [self.backButton setTitleColor:theme.accentOnGlassColor forState:UIControlStateNormal];
    [self.doneButton setTitleColor:theme.accentOnGlassColor forState:UIControlStateNormal];
    self.headerDivider.backgroundColor = theme.outerBorderColor;
    self.scrollView.indicatorStyle = theme.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleBlack;

    NSArray *headers = @[
        self.typographyHeader ?: [NSNull null],
        self.layoutHeader ?: [NSNull null],
        self.navigationHeader ?: [NSNull null],
        self.documentHeader ?: [NSNull null]
    ];
    for (id obj in headers) {
        if ([obj isKindOfClass:[UILabel class]]) {
            ((UILabel *)obj).textColor = theme.secondaryOnGlassColor;
        }
    }

    NSArray *cards = @[
        self.typographyCard ?: [NSNull null],
        self.layoutCard ?: [NSNull null],
        self.navigationCard ?: [NSNull null],
        self.documentCard ?: [NSNull null]
    ];
    for (id obj in cards) {
        if ([obj isKindOfClass:[UIView class]]) {
            UIView *v = (UIView *)obj;
            v.backgroundColor = theme.canvasColor;
            v.layer.borderColor = theme.hairlineColor.CGColor;
        }
    }

    for (UILabel *lbl in self.fieldCaptionLabels) {
        lbl.textColor = theme.inkColor;
    }
    self.tapProfileDescLabel.textColor = theme.mutedColor;
    self.rightEdgeDescLabel.textColor = theme.mutedColor;

    NSArray *segs = @[
        self.indentControl ?: [NSNull null],
        self.alignmentControl ?: [NSNull null],
        self.turnModeControl ?: [NSNull null],
        self.columnsControl ?: [NSNull null],
        self.directionControl ?: [NSNull null],
        self.tapProfileControl ?: [NSNull null],
        self.rightEdgeControl ?: [NSNull null],
        self.articleFlowControl ?: [NSNull null],
        self.inkBoldnessControl ?: [NSNull null]
    ];
    for (id obj in segs) {
        if ([obj isKindOfClass:[UISegmentedControl class]]) {
            ((UISegmentedControl *)obj).tintColor = theme.accentColor;
        }
    }

    NSArray *sliders = @[
        self.fontSizeSlider ?: [NSNull null],
        self.lineSpacingSlider ?: [NSNull null],
        self.paraSpacingSlider ?: [NSNull null],
        self.scanContrastSlider ?: [NSNull null],
        self.scanWhiteClipSlider ?: [NSNull null]
    ];
    for (id obj in sliders) {
        if ([obj isKindOfClass:[UISlider class]]) {
            UISlider *sl = (UISlider *)obj;
            sl.minimumTrackTintColor = theme.accentColor;
            sl.maximumTrackTintColor = theme.hairlineColor;
        }
    }

    NSArray *switches = @[
        self.overrideSwitch ?: [NSNull null],
        self.rememberSwitch ?: [NSNull null],
        self.hyphenationSwitch ?: [NSNull null],
        self.zoomLockSwitch ?: [NSNull null],
        self.spreadSwitch ?: [NSNull null],
        self.cbzAutoCropSwitch ?: [NSNull null],
        self.footerSwitch ?: [NSNull null],
        self.progressTrackSwitch ?: [NSNull null],
        self.darkInvertSwitch ?: [NSNull null]
    ];
    for (id obj in switches) {
        if ([obj isKindOfClass:[UISwitch class]]) {
            ((UISwitch *)obj).onTintColor = theme.accentColor;
        }
    }

    [self styleChipButton:self.fontDecBtn selected:NO theme:theme];
    [self styleChipButton:self.fontIncBtn selected:NO theme:theme];
    [self styleChipButton:self.resetScanButton selected:NO theme:theme];
    [self refreshSelectionChips];
}

- (void)styleChipButton:(nullable UIButton *)btn selected:(BOOL)selected theme:(K93Theme *)theme {
    if (!btn || !theme) return;
    btn.backgroundColor = selected
        ? [theme.accentColor colorWithAlphaComponent:theme.isDark ? 0.22 : 0.12]
        : theme.elevatedColor;
    btn.layer.borderWidth = selected ? 2.0 : 1.0;
    btn.layer.borderColor = selected ? theme.accentColor.CGColor : theme.hairlineColor.CGColor;
    [btn setTitleColor:(selected ? theme.accentColor : theme.inkColor) forState:UIControlStateNormal];
}

- (void)refreshSelectionChips {
    K93Theme *theme = self.theme;
    for (NSUInteger i = 0; i < self.fontButtons.count && i < self.fontFamilies.count; i++) {
        BOOL sel = [self.fontFamilies[i] isEqualToString:self.settings.fontFamily];
        [self styleChipButton:self.fontButtons[i] selected:sel theme:theme];
    }
    NSInteger activeMargin = 72;
    if (self.settings.marginHorizontal <= 56.0) activeMargin = 48;
    else if (self.settings.marginHorizontal >= 84.0) activeMargin = 96;
    for (UIButton *btn in self.marginButtons) {
        [self styleChipButton:btn selected:(btn.tag == activeMargin) theme:theme];
    }
    for (UIButton *btn in self.pdfCropButtons) {
        [self styleChipButton:btn selected:(btn.tag == (NSInteger)self.settings.pdfCropMode) theme:theme];
    }
    BOOL isManual = (self.settings.pdfCropMode == K93PDFCropModeManual ||
                     self.settings.pdfCropMode == K93PDFCropModeManualOddEven);
    [self styleChipButton:self.manualCropButton selected:isManual theme:theme];
    if (self.manualCropButton) {
        NSString *mTitle = isManual
            ? ((self.settings.pdfCropMode == K93PDFCropModeManualOddEven) ? @"Manual Crop (Odd/Even)" : @"Manual Crop (Active)")
            : @"Edit Manual Crop...";
        [self.manualCropButton setTitle:mTitle forState:UIControlStateNormal];
    }
}

- (void)refreshDynamicValues {
    self.fontSizeLabel.text = [NSString stringWithFormat:@"Text Size: %.0f pt", self.settings.fontSize];
    self.lineSpacingLabel.text = [NSString stringWithFormat:@"Line Spacing: %.2fx", self.settings.lineHeight];
    self.paraSpacingLabel.text = [NSString stringWithFormat:@"Paragraph Spacing: %.1f em", self.settings.paragraphSpacing];
    self.scanContrastLabel.text = [NSString stringWithFormat:@"Scan Contrast: %.2fx", self.settings.scanContrast];
    self.scanWhiteClipLabel.text = (self.settings.scanWhiteClip >= 255)
        ? @"White-Clip Dewatermark: Off"
        : [NSString stringWithFormat:@"White-Clip Dewatermark: %ld", (long)self.settings.scanWhiteClip];
    [self refreshSelectionChips];
}

- (void)emitSettingsChanged {
    [self refreshDynamicValues];
    if (self.onSettingsChanged) {
        self.onSettingsChanged([self.settings copy]);
    }
}

#pragma mark - Actions

- (void)handleBackTapped {
    K93BookSettings *latest = [self.settings copy];
    void (^backCb)(K93BookSettings *) = [self.onBackToThemesAndSettings copy];
    [self dismissOverlayWithCompletion:^{
        if (backCb) backCb(latest);
    }];
}

- (void)handleDoneTapped {
    [self dismissOverlayWithCompletion:nil];
}

- (void)handleFontChipTapped:(UIButton *)sender {
    NSUInteger idx = (NSUInteger)sender.tag;
    if (idx >= self.fontFamilies.count) return;
    self.settings.fontFamily = self.fontFamilies[idx];
    [self emitSettingsChanged];
}

- (void)handleFontDec {
    self.settings.fontSize = MAX(12.0, round(self.settings.fontSize - 1.0));
    self.fontSizeSlider.value = (float)self.settings.fontSize;
    [self emitSettingsChanged];
}

- (void)handleFontInc {
    self.settings.fontSize = MIN(34.0, round(self.settings.fontSize + 1.0));
    self.fontSizeSlider.value = (float)self.settings.fontSize;
    [self emitSettingsChanged];
}

- (void)handleFontSizeSlider:(UISlider *)slider {
    CGFloat snapped = round(slider.value);
    if (fabs(snapped - self.settings.fontSize) >= 0.5) {
        self.settings.fontSize = snapped;
        [self emitSettingsChanged];
    }
}

- (void)handleLineSpacingSlider:(UISlider *)slider {
    CGFloat snapped = round(slider.value * 20.0) / 20.0;
    self.settings.lineHeight = MAX(1.10, MIN(1.80, snapped));
    [self emitSettingsChanged];
}

- (void)handleMarginTapped:(UIButton *)sender {
    CGFloat m = (CGFloat)sender.tag;
    self.settings.marginHorizontal = m;
    self.settings.marginVertical = MAX(32.0, round(m * 0.65));
    [self emitSettingsChanged];
}

- (void)handleParaSpacingSlider:(UISlider *)slider {
    CGFloat snapped = round(slider.value * 10.0) / 10.0;
    self.settings.paragraphSpacing = MAX(0.0, MIN(1.2, snapped));
    [self emitSettingsChanged];
}

- (void)handleIndentChanged:(UISegmentedControl *)seg {
    const CGFloat vals[3] = { 0.0, 16.0, 24.0 };
    NSInteger idx = MAX(0, MIN(2, seg.selectedSegmentIndex));
    self.settings.firstLineIndent = vals[idx];
    [self emitSettingsChanged];
}

- (void)handleAlignmentChanged:(UISegmentedControl *)seg {
    self.settings.textAlignment = (seg.selectedSegmentIndex == 1) ? K93TextAlignmentJustified : K93TextAlignmentLeft;
    [self emitSettingsChanged];
}

- (void)handleOverrideChanged:(UISwitch *)sw {
    self.settings.overridePublisherStyles = sw.isOn;
    [self emitSettingsChanged];
}

- (void)handleRememberChanged:(UISwitch *)sw {
    self.rememberPerBook = sw.isOn;
    self.settings.rememberPerBook = sw.isOn;
    if (self.onRememberPerBookChanged) {
        self.onRememberPerBookChanged(sw.isOn);
    }
    [self emitSettingsChanged];
}

- (void)handleTurnModeChanged:(UISegmentedControl *)seg {
    K93PageTurnMode m = k93_page_turn_mode_normalize((int32_t)seg.selectedSegmentIndex);
    self.pageTurnMode = m;
    [K93PageStageController setSavedPageTurnMode:m];
    if (self.onPageTurnModeChanged) {
        self.onPageTurnModeChanged(m);
    }
}

- (void)handleColumnsChanged:(UISegmentedControl *)seg {
    NSInteger idx = MAX(0, MIN(2, seg.selectedSegmentIndex));
    self.settings.columnMode = (K93ColumnMode)idx;
    [self emitSettingsChanged];
}

- (void)handleHyphenationChanged:(UISwitch *)sw {
    self.settings.hyphenationEnabled = sw.isOn;
    [self emitSettingsChanged];
}

- (void)handleDirectionChanged:(UISegmentedControl *)seg {
    self.settings.readingDirection = (seg.selectedSegmentIndex == 1) ? K93ReadingDirectionRTL : K93ReadingDirectionLTR;
    [self emitSettingsChanged];
}

- (void)handleZoomLockChanged:(UISwitch *)sw {
    self.settings.zoomLock = sw.isOn;
    [self emitSettingsChanged];
}

- (void)handleSpreadChanged:(UISwitch *)sw {
    self.settings.twoPageSpread = sw.isOn;
    [self emitSettingsChanged];
}

- (void)handleCBZAutoCropChanged:(UISwitch *)sw {
    self.settings.pdfCropMode = sw.isOn ? K93PDFCropModeAutoCrop : K93PDFCropModeFitPage;
    self.settings.cropMode = (NSInteger)self.settings.pdfCropMode;
    [self emitSettingsChanged];
}

- (void)handleTapProfileChanged:(UISegmentedControl *)seg {
    K93TapProfile p = k93_tap_profile_normalize((int)seg.selectedSegmentIndex);
    self.tapProfile = p;
    self.tapProfileDescLabel.text = [NSString stringWithUTF8String:k93_tap_profile_description(p)];
    [K93ReaderChrome setSavedTapProfile:p];
    if (self.onTapProfileChanged) {
        self.onTapProfileChanged(p);
    }
}

- (void)handleRightEdgeChanged:(UISegmentedControl *)seg {
    K93RightEdgeGesture g = k93_right_edge_gesture_normalize((int)seg.selectedSegmentIndex);
    self.rightEdgeGesture = g;
    self.rightEdgeDescLabel.text = [NSString stringWithUTF8String:k93_right_edge_gesture_description(g)];
    [K93ReaderChrome setSavedRightEdgeGesture:g];
    if (self.onRightEdgeGestureChanged) {
        self.onRightEdgeGestureChanged(g);
    }
}

- (void)handleFooterSwitchChanged:(UISwitch *)sw {
    self.settings.showFooter = sw.isOn;
    [self emitSettingsChanged];
}

- (void)handleProgressTrackChanged:(UISwitch *)sw {
    self.showProgressBar = sw.isOn;
    if (self.onProgressBarChanged) {
        self.onProgressBarChanged(sw.isOn);
    }
}

- (void)handlePDFCropTapped:(UIButton *)sender {
    self.settings.pdfCropMode = (K93PDFCropMode)sender.tag;
    self.settings.cropMode = sender.tag;
    [self emitSettingsChanged];
}

- (void)handleManualCropTapped {
    void (^cb)(void) = [self.onRequestManualCrop copy];
    [self dismissOverlayWithCompletion:^{
        if (cb) cb();
    }];
}

- (void)handleArticleFlowChanged:(UISegmentedControl *)seg {
    NSInteger idx = MAX(0, MIN(2, seg.selectedSegmentIndex));
    self.settings.articleFlow = (K93ArticleFlowMode)idx;
    self.settings.twoPageSpread = (idx != 0);
    [self emitSettingsChanged];
}

- (void)handleScanContrastChanged:(UISlider *)slider {
    CGFloat val = round(slider.value * 20.0) / 20.0;
    self.settings.scanContrast = MAX(1.0, MIN(2.0, val));
    [self emitSettingsChanged];
}

- (void)handleScanWhiteClipChanged:(UISlider *)slider {
    NSInteger val = (NSInteger)llroundf(slider.value);
    self.settings.scanWhiteClip = MAX(200, MIN(255, val));
    [self emitSettingsChanged];
}

- (void)handleInkBoldnessChanged:(UISegmentedControl *)seg {
    NSInteger idx = MAX(0, MIN(2, seg.selectedSegmentIndex));
    self.settings.inkBoldness = (K93InkBoldnessMode)idx;
    [self emitSettingsChanged];
}

- (void)handleDarkInvertChanged:(UISwitch *)sw {
    self.settings.themeMode = sw.isOn ? K93ThemeModeNight : K93ThemeModeDay;
    K93Theme *newTheme = [K93Theme themeForMode:self.settings.themeMode];
    [self applyTheme:newTheme];
    [self emitSettingsChanged];
}

- (void)handleResetScanTapped {
    self.settings.scanContrast = 1.0;
    self.settings.scanWhiteClip = 255;
    self.settings.inkBoldness = K93InkBoldnessOff;
    self.scanContrastSlider.value = 1.0f;
    self.scanWhiteClipSlider.value = 255.0f;
    self.inkBoldnessControl.selectedSegmentIndex = 0;
    if (self.onResetStudySettings) {
        self.onResetStudySettings();
    }
    [self emitSettingsChanged];
}

@end
