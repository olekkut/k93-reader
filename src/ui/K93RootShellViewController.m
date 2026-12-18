#import "K93RootShellViewController.h"
#import "K93HomeViewController.h"
#import "K93LibraryViewController.h"
#import "K93OPDSViewController.h"
#import "K93WiFiTransferViewController.h"
#import "K93ModulesViewController.h"
#import "K93StorageInspectorViewController.h"
#import "K93DiagnosticsViewController.h"
#import "K93AudioPlayerViewController.h"
#import "K93ModuleRegistry.h"
#import "K93LibraryManager.h"
#import "K93Theme.h"
#import "K93GlassAssetFactory.h"
#import "K93OverlayViewController.h"

#import <math.h>

static const CGFloat kK93ShellTopBarY         = 28.0f;
static const CGFloat kK93ShellTopBarHeight    = 44.0f;
static const CGFloat kK93ShellAudioMiniBarH   = 56.0f;

#pragma mark - Crisp 1x Vector Glyphs for Floating Circular Glass Buttons

static UIImage *k93_shellSearchGlyph(UIColor *color) {
    CGSize sz = CGSizeMake(20.0f, 20.0f);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 1.0f);
    [color setStroke];
    UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(2.5f, 2.5f, 11.0f, 11.0f)];
    circle.lineWidth = 1.8f;
    [circle stroke];
    UIBezierPath *handle = [UIBezierPath bezierPath];
    handle.lineWidth = 2.0f;
    handle.lineCapStyle = kCGLineCapRound;
    [handle moveToPoint:CGPointMake(12.2f, 12.2f)];
    [handle addLineToPoint:CGPointMake(17.5f, 17.5f)];
    [handle stroke];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static UIImage *k93_shellMoreDotsGlyph(UIColor *color) {
    CGSize sz = CGSizeMake(20.0f, 20.0f);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 1.0f);
    [color setFill];
    CGFloat r = 1.8f;
    CGFloat cy = 10.0f;
    CGFloat xs[3] = { 4.0f, 10.0f, 16.0f };
    for (int i = 0; i < 3; i++) {
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(xs[i] - r, cy - r, r * 2.0f, r * 2.0f)] fill];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static UIImage *k93_shellPlayPauseGlyph(BOOL isPlaying) {
    CGSize sz = CGSizeMake(20.0f, 20.0f);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 1.0f);
    [[UIColor blackColor] setFill];
    if (isPlaying) {
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(4.0f, 3.0f, 4.0f, 14.0f) cornerRadius:1.0f] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(12.0f, 3.0f, 4.0f, 14.0f) cornerRadius:1.0f] fill];
    } else {
        UIBezierPath *tri = [UIBezierPath bezierPath];
        [tri moveToPoint:CGPointMake(5.0f, 3.0f)];
        [tri addLineToPoint:CGPointMake(17.0f, 10.0f)];
        [tri addLineToPoint:CGPointMake(5.0f, 17.0f)];
        [tri closePath];
        [tri fill];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_shellMiniCloseGlyph(void) {
    CGSize sz = CGSizeMake(18.0f, 18.0f);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 1.0f);
    [[UIColor blackColor] setStroke];
    UIBezierPath *xPath = [UIBezierPath bezierPath];
    xPath.lineWidth = 1.8f;
    xPath.lineCapStyle = kCGLineCapRound;
    [xPath moveToPoint:CGPointMake(4.0f, 4.0f)];
    [xPath addLineToPoint:CGPointMake(14.0f, 14.0f)];
    [xPath moveToPoint:CGPointMake(14.0f, 4.0f)];
    [xPath addLineToPoint:CGPointMake(4.0f, 14.0f)];
    [xPath stroke];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static NSString *k93_shellSortLabel(K93SortOrder order) {
    switch (order) {
        case K93SortOrderRecent: return @"Recent";
        case K93SortOrderTitle:  return @"Title";
        case K93SortOrderAuthor: return @"Author";
        case K93SortOrderSize:   return @"Size";
        case K93SortOrderFormat: return @"Format";
    }
    return @"Recent";
}

#pragma mark - Persistent 56 pt Bottom Audiobook Mini-Bar (Flat, Zero Blur, Zero Shadows)

@interface K93ShellAudioMiniBar : UIView
@property (nonatomic, strong) UIView *topHairline;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UIControl *bodyControl;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIButton *skipBackButton;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, copy, nullable) void (^onBodyTapped)(void);
@property (nonatomic, copy, nullable) void (^onSkipBackTapped)(void);
@property (nonatomic, copy, nullable) void (^onPlayPauseTapped)(void);
@property (nonatomic, copy, nullable) void (^onCloseTapped)(void);
- (void)applyTheme:(K93Theme *)theme;
- (void)configureWithSession:(K93AudiobookSession *)session;
@end

@implementation K93ShellAudioMiniBar

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;
        self.opaque = YES;

        _topHairline = [[UIView alloc] initWithFrame:CGRectZero];
        _topHairline.opaque = YES;
        [self addSubview:_topHairline];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.opaque = YES;
        [self addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.opaque = YES;
        [_progressTrack addSubview:_progressFill];

        _bodyControl = [[UIControl alloc] initWithFrame:CGRectZero];
        [_bodyControl addTarget:self action:@selector(handleBodyTap) forControlEvents:UIControlEventTouchUpInside];
        _bodyControl.accessibilityLabel = @"Open Audiobook Player";
        [self addSubview:_bodyControl];

        _coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES;
        _coverView.layer.cornerRadius = 0.0f;
        _coverView.opaque = YES;
        _coverView.layer.borderWidth = 1.0f;
        _coverView.userInteractionEnabled = NO;
        [_bodyControl addSubview:_coverView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.0f] ?: [UIFont boldSystemFontOfSize:14.0f];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.userInteractionEnabled = NO;
        _titleLabel.opaque = YES;
        [_bodyControl addSubview:_titleLabel];

        _metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _metaLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.userInteractionEnabled = NO;
        _metaLabel.opaque = YES;
        [_bodyControl addSubview:_metaLabel];

        _skipBackButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_skipBackButton setTitle:@"-15s" forState:UIControlStateNormal];
        _skipBackButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0f] ?: [UIFont boldSystemFontOfSize:13.0f];
        _skipBackButton.accessibilityLabel = @"Skip back 15 seconds";
        [_skipBackButton addTarget:self action:@selector(handleSkipBackTap) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_skipBackButton];

        _playPauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _playPauseButton.accessibilityLabel = @"Play or Pause";
        [_playPauseButton addTarget:self action:@selector(handlePlayPauseTap) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_playPauseButton];

        _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_closeButton setImage:k93_shellMiniCloseGlyph() forState:UIControlStateNormal];
        _closeButton.accessibilityLabel = @"Close Audiobook Player";
        [_closeButton addTarget:self action:@selector(handleCloseTap) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_closeButton];
    }
    return self;
}

- (void)handleBodyTap { if (self.onBodyTapped) self.onBodyTapped(); }
- (void)handleSkipBackTap { if (self.onSkipBackTapped) self.onSkipBackTapped(); }
- (void)handlePlayPauseTap { if (self.onPlayPauseTapped) self.onPlayPauseTapped(); }
- (void)handleCloseTap { if (self.onCloseTapped) self.onCloseTapped(); }

- (void)applyTheme:(K93Theme *)theme {
    UIColor *bg = theme.elevatedColor;
    self.backgroundColor = bg;
    self.bodyControl.backgroundColor = bg;
    self.topHairline.backgroundColor = theme.hairlineColor;
    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;
    self.coverView.layer.borderColor = theme.hairlineColor.CGColor;
    self.coverView.backgroundColor = theme.canvasColor;
    self.titleLabel.backgroundColor = bg;
    self.titleLabel.textColor = theme.inkColor;
    self.metaLabel.backgroundColor = bg;
    self.metaLabel.textColor = theme.mutedColor;
    [self.skipBackButton setTitleColor:theme.inkColor forState:UIControlStateNormal];
    self.playPauseButton.tintColor = theme.accentColor;
    self.closeButton.tintColor = theme.mutedColor;
}

- (void)configureWithSession:(K93AudiobookSession *)session {
    if (!session || !session.hasActiveBook) return;
    K93Book *book = session.book;
    self.coverView.image = session.coverImage;
    self.titleLabel.text = book.title.length > 0 ? book.title : (book.fileName ?: @"Audiobook");

    double remChap = [session currentChapterRemainingSeconds];
    NSString *remStr = K93FormatDurationSeconds(remChap);
    NSString *speedStr = [NSString stringWithFormat:@"%.2gx", session.playbackRate];
    if (session.isSleepFading) {
        self.metaLabel.text = [NSString stringWithFormat:@"-%@ left | %@ | Fading", remStr, speedStr];
    } else {
        self.metaLabel.text = [NSString stringWithFormat:@"-%@ left | %@", remStr, speedStr];
    }

    [self.playPauseButton setImage:k93_shellPlayPauseGlyph(session.isPlaying) forState:UIControlStateNormal];
    self.playPauseButton.accessibilityLabel = session.isPlaying ? @"Pause" : @"Play";

    double dur = session.durationSeconds;
    self.progressValue = (dur > 0.0) ? fmax(0.0, fmin(1.0, session.currentSeconds / dur)) : 0.0;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.bounds));
    if (w < 40.0f || h < 20.0f) return;

    self.topHairline.frame = CGRectMake(0.0f, 0.0f, w, 1.0f);

    CGFloat progH = 2.0f;
    self.progressTrack.frame = CGRectMake(0.0f, h - progH, w, progH);
    self.progressFill.frame = CGRectMake(0.0f, 0.0f, floorf((float)(w * self.progressValue)), progH);

    CGFloat btnY = floorf((float)((h - 44.0f) * 0.5f));
    CGFloat closeW = 44.0f;
    CGFloat playW  = 44.0f;
    CGFloat skipW  = 48.0f;
    CGFloat rightPad = 12.0f;
    CGFloat gap = 4.0f;

    CGFloat closeX = w - rightPad - closeW;
    CGFloat playX  = closeX - gap - playW;
    CGFloat skipX  = playX - gap - skipW;

    self.closeButton.frame     = CGRectMake(closeX, btnY, closeW, 44.0f);
    self.playPauseButton.frame = CGRectMake(playX, btnY, playW, 44.0f);
    self.skipBackButton.frame  = CGRectMake(skipX, btnY, skipW, 44.0f);

    CGFloat bodyW = MAX(80.0f, skipX - 8.0f);
    self.bodyControl.frame = CGRectMake(0.0f, 1.0f, bodyW, h - 1.0f - progH);

    CGFloat coverSize = 36.0f;
    CGFloat coverX = 16.0f;
    CGFloat coverY = floorf((float)((CGRectGetHeight(self.bodyControl.bounds) - coverSize) * 0.5f));
    self.coverView.frame = CGRectMake(coverX, coverY, coverSize, coverSize);

    CGFloat textX = coverX + coverSize + 10.0f;
    CGFloat textW = MAX(40.0f, bodyW - textX - 6.0f);
    self.titleLabel.frame = CGRectMake(textX, 9.0f, textW, 19.0f);
    self.metaLabel.frame  = CGRectMake(textX, 29.0f, textW, 16.0f);
}

@end

#pragma mark - K93RootShellViewController

@interface K93RootShellViewController () <UITextFieldDelegate, K93WiFiTransferViewControllerDelegate>

@property (nonatomic, assign, readwrite) K93ShellTab activeTab;
@property (nonatomic, strong, readwrite) K93HomeViewController *homeViewController;
@property (nonatomic, strong, readwrite) K93LibraryViewController *libraryViewController;
@property (nonatomic, strong, readwrite) K93OPDSViewController *opdsViewController;
@property (nonatomic, strong, readwrite) K93WiFiTransferViewController *centerViewController;
@property (nonatomic, weak, nullable) UIViewController *currentChildVC;

@property (nonatomic, strong) K93Theme *currentTheme;
@property (nonatomic, strong) UIView *contentContainerView;

/* Zone 1: Left Contextual Pill (120x44) */
@property (nonatomic, strong) UIView *leftPillContainer;
@property (nonatomic, strong) UIImageView *leftPillBgView;
@property (nonatomic, strong) UIButton *leftPillButton;
@property (nonatomic, strong) UIView *leftPillAccentBar;

/* Zone 2: Center Primary Capsule (364x44: 72 / 80 / 92 / 112 + 4px end insets) */
@property (nonatomic, strong) UIView *centerCapsuleContainer;
@property (nonatomic, strong) UIImageView *centerCapsuleBgView;
@property (nonatomic, strong) UIImageView *activeTabPillBgView;
@property (nonatomic, strong) UIView *activeTabAccentBar;
@property (nonatomic, copy) NSArray<UIButton *> *tabButtons;

/* Zone 3: Right Action Cluster (98x44: 44x44 Search + 10 gap + 44x44 More) */
@property (nonatomic, strong) UIView *searchBtnContainer;
@property (nonatomic, strong) UIImageView *searchBtnBgView;
@property (nonatomic, strong) UIButton *searchButton;
@property (nonatomic, strong) UIView *moreBtnContainer;
@property (nonatomic, strong) UIImageView *moreBtnBgView;
@property (nonatomic, strong) UIButton *moreButton;

/* Expanded 480px Floating FTS4 Search Capsule */
@property (nonatomic, assign) BOOL isSearchExpanded;
@property (nonatomic, strong) UIView *searchCapsuleContainer;
@property (nonatomic, strong) UIImageView *searchCapsuleBgView;
@property (nonatomic, strong) UIImageView *searchCapsuleIconView;
@property (nonatomic, strong) UITextField *searchTextField;
@property (nonatomic, strong) UIButton *searchCancelButton;

/* Multi-Select Morphing Floating Batch Toolbar */
@property (nonatomic, strong) UIView *batchCapsuleContainer;
@property (nonatomic, strong) UIImageView *batchCapsuleBgView;
@property (nonatomic, strong) UIButton *batchCountButton;
@property (nonatomic, strong) UIButton *batchCollectionButton;
@property (nonatomic, strong) UIButton *batchStatusButton;
@property (nonatomic, strong) UIButton *batchDeleteButton;
@property (nonatomic, strong) UIButton *batchDoneButton;
@property (nonatomic, copy) NSArray<UIView *> *batchDividers;

/* Persistent 56pt Bottom Audiobook Mini-Bar */
@property (nonatomic, strong) K93ShellAudioMiniBar *audioMiniBar;

@end

@implementation K93RootShellViewController

+ (NSArray<NSString *> *)tabTitles {
    return @[@"Home", @"Library", @"Discover", @"Web Server"];
}

- (K93OPDSViewController *)discoverViewController {
    return self.opdsViewController;
}

- (K93WiFiTransferViewController *)webServerViewController {
    return self.centerViewController;
}

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _currentTheme = [K93Theme currentGlobalTheme];
        _activeTab = K93ShellTabLibrary;
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.currentTheme.statusBarStyle;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.automaticallyAdjustsScrollViewInsets = NO;

    /* Pre-bake 9-slice specular glass templates for active theme (31.56 KB total) */
    [K93GlassAssetFactory prebakeAssetsForTheme:self.currentTheme];

    self.contentContainerView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.contentContainerView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.contentContainerView];

    [self setupChildViewControllers];
    [self buildFloatingTopBar];
    [self buildExpandedSearchCapsule];
    [self buildBatchToolbarCapsule];
    [self buildAudioMiniBar];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(handleThemeChanged:)
               name:K93ThemeDidChangeNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleReduceTransparencyChanged:)
               name:UIAccessibilityReduceTransparencyStatusDidChangeNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleAudiobookSessionChanged:)
               name:K93AudiobookSessionStateDidChangeNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleAudiobookSessionChanged:)
               name:K93AudiobookSessionTimeDidChangeNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleModuleRegistryChanged:)
               name:K93ModuleRegistryDidChangeNotification
             object:nil];

    [self applyTheme:self.currentTheme];
    [self selectTab:K93ShellTabLibrary];
    [self updateAudioMiniBarVisibilityAndContent];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    K93Theme *latest = [K93Theme currentGlobalTheme];
    if (latest.mode != self.currentTheme.mode) {
        [self applyTheme:latest];
    }
    [self syncTopChromeState];
    [self updateAudioMiniBarVisibilityAndContent];
}

#pragma mark - Child Controllers

- (void)setupChildViewControllers {
    __weak typeof(self) weakSelf = self;

    self.libraryViewController = [[K93LibraryViewController alloc] init];
    self.libraryViewController.shellHostViewController = self;
    self.libraryViewController.onShellStateChanged = ^{
        [weakSelf syncTopChromeState];
    };

    self.homeViewController = [[K93HomeViewController alloc] init];
    self.homeViewController.onOpenBook = ^(K93Book *book) {
        [weakSelf.libraryViewController openBook:book];
    };
    self.homeViewController.onShowBookMenu = ^(K93Book *book, CGRect sourceRect, UIView *sourceView) {
        [weakSelf.libraryViewController showBookActionSheetForBook:book
                                                        sourceRect:sourceRect
                                                        sourceView:sourceView];
    };
    self.homeViewController.onShellStateChanged = ^{
        [weakSelf syncTopChromeState];
    };

    self.opdsViewController = [[K93OPDSViewController alloc] initWithCatalogListForThemeMode:self.currentTheme.mode];
    self.opdsViewController.embeddedInShell = YES;

    self.centerViewController = [[K93WiFiTransferViewController alloc] initWithWiFiServer:nil
                                                                                themeMode:self.currentTheme.mode];
    self.centerViewController.embeddedInShell = YES;
    self.centerViewController.delegate = self;
}

- (UIViewController *)viewControllerForTab:(K93ShellTab)tab {
    switch (tab) {
        case K93ShellTabHome:      return self.homeViewController;
        case K93ShellTabLibrary:   return self.libraryViewController;
        case K93ShellTabDiscover:  return self.opdsViewController;
        case K93ShellTabWebServer: return self.centerViewController;
    }
    return self.libraryViewController;
}

- (void)selectTab:(K93ShellTab)tab {
    if (tab != K93ShellTabLibrary && self.libraryViewController.isSelectionMode) {
        [self.libraryViewController exitSelectionMode];
    }

    self.activeTab = tab;
    UIViewController *nextVC = [self viewControllerForTab:tab];
    if (self.currentChildVC != nextVC) {
        if (self.currentChildVC) {
            [self.currentChildVC willMoveToParentViewController:nil];
            [self.currentChildVC.view removeFromSuperview];
            [self.currentChildVC removeFromParentViewController];
        }
        [self addChildViewController:nextVC];
        nextVC.view.frame = self.contentContainerView.bounds;
        nextVC.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.contentContainerView addSubview:nextVC.view];
        [nextVC didMoveToParentViewController:self];
        self.currentChildVC = nextVC;
    }

    if (tab == K93ShellTabHome) {
        [self.homeViewController reloadHomeData];
    } else if (tab == K93ShellTabLibrary) {
        [self.libraryViewController reloadBooksFromDatabase];
    }

    [self syncTopChromeState];
    [self.view setNeedsLayout];
}

- (void)handleExternalBookImport {
    [self selectTab:K93ShellTabLibrary];
    [self.libraryViewController reloadLibraryFromDisk];
}

#pragma mark - Build Floating Top Capsule Chrome

- (void)buildFloatingTopBar {
    /* Zone 1: Left Contextual Pill (120x44) */
    self.leftPillContainer = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.leftPillContainer];

    self.leftPillBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.leftPillBgView.userInteractionEnabled = NO;
    [self.leftPillContainer addSubview:self.leftPillBgView];

    self.leftPillButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.leftPillButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    self.leftPillButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.leftPillButton.contentEdgeInsets = UIEdgeInsetsMake(0.0f, 10.0f, 0.0f, 10.0f);
    [self.leftPillButton addTarget:self action:@selector(handleLeftPillTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.leftPillContainer addSubview:self.leftPillButton];

    self.leftPillAccentBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.leftPillAccentBar.userInteractionEnabled = NO;
    self.leftPillAccentBar.hidden = YES;
    [self.leftPillContainer addSubview:self.leftPillAccentBar];

    /* Zone 2: Center Primary Capsule (328x44) */
    self.centerCapsuleContainer = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.centerCapsuleContainer];

    self.centerCapsuleBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.centerCapsuleBgView.userInteractionEnabled = NO;
    [self.centerCapsuleContainer addSubview:self.centerCapsuleBgView];

    self.activeTabPillBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.activeTabPillBgView.userInteractionEnabled = NO;
    [self.centerCapsuleContainer addSubview:self.activeTabPillBgView];

    self.activeTabAccentBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.activeTabAccentBar.userInteractionEnabled = NO;
    [self.centerCapsuleContainer addSubview:self.activeTabAccentBar];

    NSArray<NSString *> *titles = [[self class] tabTitles];
    NSMutableArray<UIButton *> *btns = [NSMutableArray arrayWithCapacity:4];
    for (NSInteger i = 0; i < 4; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = i;
        [b setTitle:titles[(NSUInteger)i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
        b.titleLabel.lineBreakMode = NSLineBreakByClipping;
        [b addTarget:self action:@selector(handleTabButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.centerCapsuleContainer addSubview:b];
        [btns addObject:b];
    }
    self.tabButtons = btns;

    /* Zone 3: Right Action Cluster (Search 44x44 + 10 gap + More 44x44 = 98x44) */
    self.searchBtnContainer = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.searchBtnContainer];

    self.searchBtnBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.searchBtnBgView.userInteractionEnabled = NO;
    [self.searchBtnContainer addSubview:self.searchBtnBgView];

    self.searchButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.searchButton.accessibilityLabel = @"Search";
    [self.searchButton addTarget:self action:@selector(handleSearchButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.searchBtnContainer addSubview:self.searchButton];

    self.moreBtnContainer = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.moreBtnContainer];

    self.moreBtnBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.moreBtnBgView.userInteractionEnabled = NO;
    [self.moreBtnContainer addSubview:self.moreBtnBgView];

    self.moreButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.moreButton.accessibilityLabel = @"More";
    [self.moreButton addTarget:self action:@selector(handleMoreButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.moreBtnContainer addSubview:self.moreButton];
}

- (void)buildExpandedSearchCapsule {
    self.searchCapsuleContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.searchCapsuleContainer.hidden = YES;
    [self.view addSubview:self.searchCapsuleContainer];

    self.searchCapsuleBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.searchCapsuleBgView.userInteractionEnabled = NO;
    [self.searchCapsuleContainer addSubview:self.searchCapsuleBgView];

    self.searchCapsuleIconView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.searchCapsuleIconView.contentMode = UIViewContentModeCenter;
    self.searchCapsuleIconView.userInteractionEnabled = NO;
    [self.searchCapsuleContainer addSubview:self.searchCapsuleIconView];

    self.searchTextField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.searchTextField.font = [UIFont fontWithName:@"HelveticaNeue" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    self.searchTextField.returnKeyType = UIReturnKeySearch;
    self.searchTextField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.searchTextField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchTextField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchTextField.delegate = self;
    [self.searchTextField addTarget:self action:@selector(handleSearchTextChanged:) forControlEvents:UIControlEventEditingChanged];
    [self.searchCapsuleContainer addSubview:self.searchTextField];

    self.searchCancelButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.searchCancelButton setTitle:@"Cancel" forState:UIControlStateNormal];
    self.searchCancelButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    [self.searchCancelButton addTarget:self action:@selector(collapseSearchCapsuleAndClear:) forControlEvents:UIControlEventTouchUpInside];
    [self.searchCapsuleContainer addSubview:self.searchCancelButton];
}

- (void)buildBatchToolbarCapsule {
    self.batchCapsuleContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.batchCapsuleContainer.hidden = YES;
    [self.view addSubview:self.batchCapsuleContainer];

    self.batchCapsuleBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.batchCapsuleBgView.userInteractionEnabled = NO;
    [self.batchCapsuleContainer addSubview:self.batchCapsuleBgView];

    UIFont *btnFont = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];

    self.batchCountButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.batchCountButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:14.0f] ?: [UIFont boldSystemFontOfSize:14.0f];
    [self.batchCountButton addTarget:self action:@selector(handleBatchCountTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.batchCapsuleContainer addSubview:self.batchCountButton];

    self.batchCollectionButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.batchCollectionButton setTitle:@"Collection" forState:UIControlStateNormal];
    self.batchCollectionButton.titleLabel.font = btnFont;
    [self.batchCollectionButton addTarget:self action:@selector(handleBatchCollectionTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.batchCapsuleContainer addSubview:self.batchCollectionButton];

    self.batchStatusButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.batchStatusButton setTitle:@"Mark Read" forState:UIControlStateNormal];
    self.batchStatusButton.titleLabel.font = btnFont;
    [self.batchStatusButton addTarget:self action:@selector(handleBatchStatusTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.batchCapsuleContainer addSubview:self.batchStatusButton];

    self.batchDeleteButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.batchDeleteButton setTitle:@"Delete" forState:UIControlStateNormal];
    self.batchDeleteButton.titleLabel.font = btnFont;
    [self.batchDeleteButton addTarget:self action:@selector(handleBatchDeleteTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.batchCapsuleContainer addSubview:self.batchDeleteButton];

    self.batchDoneButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.batchDoneButton setTitle:@"Done" forState:UIControlStateNormal];
    self.batchDoneButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:14.0f] ?: [UIFont boldSystemFontOfSize:14.0f];
    [self.batchDoneButton addTarget:self action:@selector(handleBatchDoneTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.batchCapsuleContainer addSubview:self.batchDoneButton];

    NSMutableArray<UIView *> *divs = [NSMutableArray arrayWithCapacity:4];
    for (int i = 0; i < 4; i++) {
        UIView *d = [[UIView alloc] initWithFrame:CGRectZero];
        d.userInteractionEnabled = NO;
        [self.batchCapsuleContainer addSubview:d];
        [divs addObject:d];
    }
    self.batchDividers = divs;
}

- (void)buildAudioMiniBar {
    self.audioMiniBar = [[K93ShellAudioMiniBar alloc] initWithFrame:CGRectZero];
    self.audioMiniBar.hidden = YES;
    __weak typeof(self) weakSelf = self;
    self.audioMiniBar.onBodyTapped = ^{
        K93Book *activeBook = [K93AudiobookSession sharedSession].book;
        if (activeBook) {
            [weakSelf.libraryViewController presentAudiobookSheetForBook:activeBook];
        }
    };
    self.audioMiniBar.onSkipBackTapped = ^{
        [[K93AudiobookSession sharedSession] skipBackward:15.0];
    };
    self.audioMiniBar.onPlayPauseTapped = ^{
        [[K93AudiobookSession sharedSession] togglePlayPause];
    };
    self.audioMiniBar.onCloseTapped = ^{
        [[K93AudiobookSession sharedSession] closeSession];
    };
    [self.view addSubview:self.audioMiniBar];
}

#pragma mark - Theme & State Sync

- (void)applyTheme:(K93Theme *)theme {
    self.currentTheme = theme ?: [K93Theme currentGlobalTheme];
    [K93GlassAssetFactory prebakeAssetsForTheme:self.currentTheme];

    self.view.backgroundColor = self.currentTheme.libraryBackgroundColor;
    self.contentContainerView.backgroundColor = self.currentTheme.libraryBackgroundColor;

    UIImage *capsuleImg = [K93GlassAssetFactory capsulePillImageForTheme:self.currentTheme];
    UIImage *circleImg  = [K93GlassAssetFactory circleButtonImageForTheme:self.currentTheme];
    UIImage *activeImg  = [K93GlassAssetFactory activeTabPillImageForTheme:self.currentTheme];

    self.leftPillBgView.image = capsuleImg;
    [self.leftPillButton setTitleColor:self.currentTheme.primaryOnGlassColor forState:UIControlStateNormal];
    self.leftPillAccentBar.backgroundColor = self.currentTheme.accentOnGlassColor;

    self.centerCapsuleBgView.image = capsuleImg;
    self.activeTabPillBgView.image = activeImg;
    self.activeTabAccentBar.backgroundColor = self.currentTheme.accentOnGlassColor;

    self.searchBtnBgView.image = circleImg;
    self.moreBtnBgView.image = circleImg;
    UIImage *searchGlyph = k93_shellSearchGlyph(self.currentTheme.primaryOnGlassColor);
    UIImage *moreGlyph = k93_shellMoreDotsGlyph(self.currentTheme.primaryOnGlassColor);
    [self.searchButton setImage:searchGlyph forState:UIControlStateNormal];
    [self.moreButton setImage:moreGlyph forState:UIControlStateNormal];

    self.searchCapsuleBgView.image = capsuleImg;
    self.searchCapsuleIconView.image = k93_shellSearchGlyph(self.currentTheme.secondaryOnGlassColor);
    self.searchTextField.textColor = self.currentTheme.primaryOnGlassColor;
    self.searchTextField.tintColor = self.currentTheme.accentOnGlassColor;
    self.searchTextField.keyboardAppearance = self.currentTheme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    self.searchTextField.attributedPlaceholder =
        [[NSAttributedString alloc] initWithString:@"Search titles, authors, notes..."
                                        attributes:@{ NSForegroundColorAttributeName: self.currentTheme.secondaryOnGlassColor }];
    [self.searchCancelButton setTitleColor:self.currentTheme.accentOnGlassColor forState:UIControlStateNormal];

    self.batchCapsuleBgView.image = capsuleImg;
    [self.batchCountButton setTitleColor:self.currentTheme.primaryOnGlassColor forState:UIControlStateNormal];
    [self.batchCollectionButton setTitleColor:self.currentTheme.primaryOnGlassColor forState:UIControlStateNormal];
    [self.batchCollectionButton setTitleColor:self.currentTheme.secondaryOnGlassColor forState:UIControlStateDisabled];
    [self.batchStatusButton setTitleColor:self.currentTheme.primaryOnGlassColor forState:UIControlStateNormal];
    [self.batchStatusButton setTitleColor:self.currentTheme.secondaryOnGlassColor forState:UIControlStateDisabled];
    [self.batchDeleteButton setTitleColor:self.currentTheme.destructiveOnGlassColor forState:UIControlStateNormal];
    [self.batchDeleteButton setTitleColor:self.currentTheme.secondaryOnGlassColor forState:UIControlStateDisabled];
    [self.batchDoneButton setTitleColor:self.currentTheme.accentOnGlassColor forState:UIControlStateNormal];
    for (UIView *d in self.batchDividers) {
        d.backgroundColor = self.currentTheme.outerBorderColor;
    }

    [self.audioMiniBar applyTheme:self.currentTheme];
    [self syncTopChromeState];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)syncTopChromeState {
    if (self.isSearchExpanded &&
        self.libraryViewController.searchQuery.length == 0 &&
        self.searchTextField.text.length > 0 &&
        !self.searchTextField.isFirstResponder) {
        self.searchTextField.text = @"";
        self.isSearchExpanded = NO;
    }
    BOOL multiSelect = (self.activeTab == K93ShellTabLibrary && self.libraryViewController.isSelectionMode);
    BOOL searchActive = (!multiSelect && self.isSearchExpanded);
    BOOL normalChrome = (!multiSelect && !searchActive);

    self.leftPillContainer.hidden = !normalChrome;
    self.centerCapsuleContainer.hidden = !normalChrome;
    self.searchBtnContainer.hidden = !normalChrome;
    self.moreBtnContainer.hidden = !normalChrome;
    self.searchCapsuleContainer.hidden = !searchActive;
    self.batchCapsuleContainer.hidden = !multiSelect;

    /* Left contextual pill text */
    NSString *leftTitle = @"Collections";
    BOOL showLeftAccent = NO;
    switch (self.activeTab) {
        case K93ShellTabHome:
            leftTitle = self.homeViewController.leftPillTitle;
            break;
        case K93ShellTabLibrary:
            leftTitle = self.libraryViewController.leftPillTitle;
            showLeftAccent = ![leftTitle isEqualToString:@"Collections"];
            break;
        case K93ShellTabDiscover:
            leftTitle = @"Sources";
            break;
        case K93ShellTabWebServer:
            leftTitle = self.centerViewController.isServerRunning ? @"Server On" : @"Server Off";
            showLeftAccent = self.centerViewController.isServerRunning;
            break;
    }
    [self.leftPillButton setTitle:leftTitle forState:UIControlStateNormal];
    self.leftPillAccentBar.hidden = !showLeftAccent;

    /* Center primary capsule tab colors (WCAG rule: primaryOnGlassColor + 2px accent underline on active pill!) */
    for (NSUInteger i = 0; i < self.tabButtons.count; i++) {
        UIButton *btn = self.tabButtons[i];
        BOOL isActive = ((K93ShellTab)i == self.activeTab);
        [btn setTitleColor:(isActive ? self.currentTheme.primaryOnGlassColor : self.currentTheme.secondaryOnGlassColor)
                  forState:UIControlStateNormal];
    }

    /* Multi-select batch toolbar counts & enabled states */
    if (multiSelect) {
        NSUInteger count = self.libraryViewController.selectedBookCount;
        [self.batchCountButton setTitle:[NSString stringWithFormat:@"%lu Selected", (unsigned long)count]
                               forState:UIControlStateNormal];
        BOOL hasSel = (count > 0);
        self.batchCollectionButton.enabled = hasSel;
        self.batchStatusButton.enabled = hasSel;
        self.batchDeleteButton.enabled = hasSel;
    }

    [self.view setNeedsLayout];
}

- (void)updateAudioMiniBarVisibilityAndContent {
    K93AudiobookSession *session = [K93AudiobookSession sharedSession];
    BOOL active = session.hasActiveBook;
    BOOL changed = (self.audioMiniBar.hidden == active);
    self.audioMiniBar.hidden = !active;
    if (active) {
        [self.audioMiniBar configureWithSession:session];
    }
    CGFloat bottomInset = active ? kK93ShellAudioMiniBarH : 0.0f;
    self.homeViewController.bottomContentInset = bottomInset;
    self.libraryViewController.bottomContentInset = bottomInset;
    self.opdsViewController.bottomContentInset = bottomInset;
    self.centerViewController.bottomContentInset = bottomInset;
    if (changed) {
        [self.view setNeedsLayout];
    }
}

#pragma mark - Integer-Snapped Layout (Blueprint Section 3.1 Exact Geometry)

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.view.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.view.bounds));
    if (w < 200.0f || h < 200.0f) return;

    self.contentContainerView.frame = CGRectMake(0.0f, 0.0f, w, h);

    BOOL isLandscape = (w > h);
    CGFloat sideM = isLandscape ? 24.0f : 16.0f;
    CGFloat topY = kK93ShellTopBarY;
    CGFloat barH = kK93ShellTopBarHeight;

    /* Zone 1: Left Contextual Pill: Portrait x=16..136 (120), Landscape x=24..144 (120) */
    CGFloat leftW = 120.0f;
    self.leftPillContainer.frame = CGRectMake(sideM, topY, leftW, barH);
    self.leftPillBgView.frame = self.leftPillContainer.bounds;
    self.leftPillButton.frame = self.leftPillContainer.bounds;
    self.leftPillAccentBar.frame = CGRectMake(floorf((leftW - 28.0f) * 0.5f), barH - 6.0f, 28.0f, 2.0f);

    /* Zone 2: Center Primary Capsule: 364x44 (Portrait x=202..566, Landscape x=330..694) */
    CGFloat centerW = 364.0f;
    CGFloat centerX = floorf((float)((w - centerW) * 0.5f));
    self.centerCapsuleContainer.frame = CGRectMake(centerX, topY, centerW, barH);
    self.centerCapsuleBgView.frame = self.centerCapsuleContainer.bounds;

    /* Exact tab widths: Home=72, Library=80, Discover=92, Web Server=112 + 4 px end insets = 364 px */
    const CGFloat tabWidths[4] = { 72.0f, 80.0f, 92.0f, 112.0f };
    CGFloat tx = 4.0f;
    for (NSUInteger i = 0; i < 4 && i < self.tabButtons.count; i++) {
        CGFloat tw = tabWidths[i];
        self.tabButtons[i].frame = CGRectMake(tx, 0.0f, tw, barH);
        if ((K93ShellTab)i == self.activeTab) {
            self.activeTabPillBgView.frame = CGRectMake(tx, 4.0f, tw, 36.0f);
            CGFloat barW = 28.0f;
            self.activeTabAccentBar.frame = CGRectMake(tx + floorf((tw - barW) * 0.5f), 36.0f, barW, 2.0f);
        }
        tx += tw;
    }

    /* Zone 3: Right Action Cluster: Portrait x=654..752 (98), Landscape x=902..1000 (98) */
    CGFloat moreX = w - sideM - 44.0f;
    CGFloat searchX = moreX - 10.0f - 44.0f;
    self.searchBtnContainer.frame = CGRectMake(searchX, topY, 44.0f, 44.0f);
    self.searchBtnBgView.frame = self.searchBtnContainer.bounds;
    self.searchButton.frame = self.searchBtnContainer.bounds;

    self.moreBtnContainer.frame = CGRectMake(moreX, topY, 44.0f, 44.0f);
    self.moreBtnBgView.frame = self.moreBtnContainer.bounds;
    self.moreButton.frame = self.moreBtnContainer.bounds;

    /* Expanded 480 px Floating FTS4 Search Capsule */
    CGFloat sCapW = floorf((float)MIN(480.0f, w - sideM * 2.0f));
    CGFloat sCapX = floorf((float)((w - sCapW) * 0.5f));
    self.searchCapsuleContainer.frame = CGRectMake(sCapX, topY, sCapW, barH);
    self.searchCapsuleBgView.frame = self.searchCapsuleContainer.bounds;
    self.searchCapsuleIconView.frame = CGRectMake(12.0f, 12.0f, 20.0f, 20.0f);
    CGFloat cancelW = 68.0f;
    self.searchCancelButton.frame = CGRectMake(sCapW - cancelW - 6.0f, 0.0f, cancelW, barH);
    self.searchTextField.frame = CGRectMake(38.0f, 2.0f, MAX(80.0f, sCapW - 38.0f - cancelW - 10.0f), barH - 4.0f);

    /* Multi-Select Morphing Floating Batch Toolbar */
    CGFloat bCapW = floorf((float)MIN(620.0f, w - sideM * 2.0f));
    CGFloat bCapX = floorf((float)((w - bCapW) * 0.5f));
    self.batchCapsuleContainer.frame = CGRectMake(bCapX, topY, bCapW, barH);
    self.batchCapsuleBgView.frame = self.batchCapsuleContainer.bounds;

    CGFloat countW = floorf((float)(bCapW * 0.24f));
    CGFloat colW   = floorf((float)(bCapW * 0.21f));
    CGFloat statW  = floorf((float)(bCapW * 0.21f));
    CGFloat delW   = floorf((float)(bCapW * 0.17f));
    CGFloat doneW  = bCapW - countW - colW - statW - delW;
    CGFloat bx = 0.0f;
    self.batchCountButton.frame      = CGRectMake(bx, 0.0f, countW, barH); bx += countW;
    self.batchDividers[0].frame      = CGRectMake(bx, 10.0f, 1.0f, 24.0f);
    self.batchCollectionButton.frame = CGRectMake(bx, 0.0f, colW, barH);   bx += colW;
    self.batchDividers[1].frame      = CGRectMake(bx, 10.0f, 1.0f, 24.0f);
    self.batchStatusButton.frame     = CGRectMake(bx, 0.0f, statW, barH);  bx += statW;
    self.batchDividers[2].frame      = CGRectMake(bx, 10.0f, 1.0f, 24.0f);
    self.batchDeleteButton.frame     = CGRectMake(bx, 0.0f, delW, barH);   bx += delW;
    self.batchDividers[3].frame      = CGRectMake(bx, 10.0f, 1.0f, 24.0f);
    self.batchDoneButton.frame       = CGRectMake(bx, 0.0f, doneW, barH);

    /* Persistent 56 pt Bottom Audiobook Mini-Bar */
    self.audioMiniBar.frame = CGRectMake(0.0f, h - kK93ShellAudioMiniBarH, w, kK93ShellAudioMiniBarH);
}

#pragma mark - Actions

- (void)handleLeftPillTapped {
    switch (self.activeTab) {
        case K93ShellTabHome:
            [self.homeViewController presentGoalSettingsPrompt];
            break;
        case K93ShellTabLibrary:
            [self.libraryViewController presentCollectionsPopoverFromHostView:self.view];
            break;
        case K93ShellTabDiscover:
            [self.opdsViewController presentCatalogsMenuFromSourceView:self.leftPillContainer
                                                                  rect:self.leftPillContainer.bounds];
            break;
        case K93ShellTabWebServer:
            [self.centerViewController toggleServerQuick];
            [self syncTopChromeState];
            break;
    }
}

- (void)handleTabButtonTapped:(UIButton *)sender {
    K93ShellTab nextTab = (K93ShellTab)sender.tag;
    [self selectTab:nextTab];
}

- (void)handleSearchButtonTapped {
    self.isSearchExpanded = YES;
    self.searchTextField.text = self.libraryViewController.searchQuery ?: @"";
    [self syncTopChromeState];
    [self.searchTextField becomeFirstResponder];
}

- (void)collapseSearchCapsuleAndClear:(id)sender {
    (void)sender;
    [self.searchTextField resignFirstResponder];
    self.searchTextField.text = @"";
    self.isSearchExpanded = NO;
    [self.libraryViewController setSearchQueryText:@""];
    [self syncTopChromeState];
}

- (void)handleSearchTextChanged:(UITextField *)tf {
    if (self.activeTab != K93ShellTabLibrary) {
        [self selectTab:K93ShellTabLibrary];
    }
    [self.libraryViewController setSearchQueryText:(tf.text ?: @"")];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    if (textField.text.length == 0) {
        self.isSearchExpanded = NO;
        [self syncTopChromeState];
    }
    return YES;
}

- (void)handleBatchCountTapped {
    [self.libraryViewController toggleSelectAllBooks];
}

- (void)handleBatchCollectionTapped {
    [self.libraryViewController triggerBatchCollectionFromView:self.batchCollectionButton
                                                          rect:self.batchCollectionButton.bounds];
}

- (void)handleBatchStatusTapped {
    [self.libraryViewController triggerBatchStatusFromView:self.batchStatusButton
                                                      rect:self.batchStatusButton.bounds];
}

- (void)handleBatchDeleteTapped {
    [self.libraryViewController triggerBatchDeleteFromView:self.batchDeleteButton
                                                      rect:self.batchDeleteButton.bounds];
}

- (void)handleBatchDoneTapped {
    [self.libraryViewController exitSelectionMode];
}

#pragma mark - More Menu, Sort Submenu, Theme Submenu & Utility Sheets

- (void)handleMoreButtonTapped {
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;

    BOOL isGrid = self.libraryViewController.isGridMode;
    NSString *gridListTitle = isGrid ? @"List View" : @"Grid View";
    [actions addObject:[K93MenuAction actionWithTitle:gridListTitle
                                             subtitle:@"Switch Library layout"
                                           detailText:nil
                                             iconName:(isGrid ? @"list" : @"grid")
                                                style:K93MenuActionStyleDefault
                                              checked:NO
                                              handler:^{
        if (weakSelf.activeTab != K93ShellTabLibrary) {
            [weakSelf selectTab:K93ShellTabLibrary];
        }
        [weakSelf.libraryViewController toggleGridListMode];
    }]];

    NSString *densityName = [K93LibraryViewController displayNameForGridDensity:self.libraryViewController.gridDensity];
    [actions addObject:[K93MenuAction actionWithTitle:[NSString stringWithFormat:@"Grid Density: %@", densityName]
                                             subtitle:nil
                                           detailText:nil
                                             iconName:@"density"
                                                style:K93MenuActionStyleDefault
                                              checked:NO
                                              handler:^{
        [weakSelf presentGridDensityMenu];
    }]];

    [actions addObject:[K93MenuAction actionWithTitle:@"Sort By"
                                             subtitle:nil
                                           detailText:k93_shellSortLabel(self.libraryViewController.sortOrder)
                                             iconName:@"sort"
                                                style:K93MenuActionStyleDefault
                                              checked:NO
                                              handler:^{
        [weakSelf presentSortMenu];
    }]];

    [actions addObject:[K93MenuAction actionWithTitle:@"Select Books"
                                             subtitle:@"Batch add to collection, mark read, or delete"
                                           detailText:nil
                                             iconName:@"select"
                                                style:K93MenuActionStyleDefault
                                              checked:NO
                                              handler:^{
        if (weakSelf.activeTab != K93ShellTabLibrary) {
            [weakSelf selectTab:K93ShellTabLibrary];
        }
        [weakSelf.libraryViewController enterSelectionMode];
    }]];

    [actions addObject:[K93MenuAction actionWithTitle:@"Theme"
                                             subtitle:nil
                                           detailText:(self.currentTheme.displayName ?: @"Day Paper")
                                             iconName:@"theme"
                                                style:K93MenuActionStyleDefault
                                              checked:NO
                                              handler:^{
        [weakSelf presentThemeMenu];
    }]];

    if ([reg isModuleEnabled:K93ModuleIdKoSync]) {
        [actions addObject:[K93MenuAction actionWithTitle:@"KOReader Sync (kosync)"
                                                 iconName:@"sync"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            [weakSelf.libraryViewController openKoSyncSettings];
        }]];
    }

    [actions addObject:[K93MenuAction sectionHeaderWithTitle:@"Tools & Maintenance"]];

    [actions addObject:[K93MenuAction actionWithTitle:@"Modules & Extensions"
                                             iconName:@"modules"
                                                style:K93MenuActionStyleDefault
                                              handler:^{
        [weakSelf openModulesSheet];
    }]];

    [actions addObject:[K93MenuAction actionWithTitle:@"Storage Inspector"
                                             iconName:@"storage"
                                                style:K93MenuActionStyleDefault
                                              handler:^{
        [weakSelf openStorageInspectorSheet];
    }]];

    [actions addObject:[K93MenuAction actionWithTitle:@"About & Diagnostics"
                                             iconName:@"diagnostics"
                                                style:K93MenuActionStyleDefault
                                              handler:^{
        [weakSelf openDiagnosticsSheet];
    }]];

    [actions addObject:[K93MenuAction actionWithTitle:@"Rescan Library"
                                             iconName:@"sync"
                                                style:K93MenuActionStyleDefault
                                              handler:^{
        [weakSelf.libraryViewController reloadLibraryFromDisk];
        [weakSelf.homeViewController reloadHomeData];
    }]];

    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];

    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"Library & Tools"
                                     message:nil
                                     actions:actions
                                  sourceView:self.moreBtnContainer
                                  sourceRect:self.moreBtnContainer.bounds
                                       theme:self.currentTheme];
}

- (void)presentGridDensityMenu {
    K93LibraryGridDensity cur = self.libraryViewController.gridDensity;
    __weak typeof(self) weakSelf = self;
    NSArray<K93MenuAction *> *actions = @[
        [K93MenuAction actionWithTitle:@"Compact"
                              subtitle:@"5 cols Portrait, 6 cols Landscape"
                            detailText:nil
                              iconName:@"density"
                                 style:K93MenuActionStyleDefault
                               checked:(cur == K93LibraryGridDensityCompact)
                               handler:^{
            if (weakSelf.activeTab != K93ShellTabLibrary) {
                [weakSelf selectTab:K93ShellTabLibrary];
            }
            if (!weakSelf.libraryViewController.isGridMode) {
                [weakSelf.libraryViewController toggleGridListMode];
            }
            [weakSelf.libraryViewController setGridDensityAndReload:K93LibraryGridDensityCompact];
        }],
        [K93MenuAction actionWithTitle:@"Standard"
                              subtitle:@"4 cols Portrait, 5 cols Landscape"
                            detailText:nil
                              iconName:@"density"
                                 style:K93MenuActionStyleDefault
                               checked:(cur == K93LibraryGridDensityStandard)
                               handler:^{
            if (weakSelf.activeTab != K93ShellTabLibrary) {
                [weakSelf selectTab:K93ShellTabLibrary];
            }
            if (!weakSelf.libraryViewController.isGridMode) {
                [weakSelf.libraryViewController toggleGridListMode];
            }
            [weakSelf.libraryViewController setGridDensityAndReload:K93LibraryGridDensityStandard];
        }],
        [K93MenuAction actionWithTitle:@"Large"
                              subtitle:@"3 cols Portrait, 4 cols Landscape"
                            detailText:nil
                              iconName:@"grid"
                                 style:K93MenuActionStyleDefault
                               checked:(cur == K93LibraryGridDensityLarge)
                               handler:^{
            if (weakSelf.activeTab != K93ShellTabLibrary) {
                [weakSelf selectTab:K93ShellTabLibrary];
            }
            if (!weakSelf.libraryViewController.isGridMode) {
                [weakSelf.libraryViewController toggleGridListMode];
            }
            [weakSelf.libraryViewController setGridDensityAndReload:K93LibraryGridDensityLarge];
        }],
        [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]
    ];

    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"Grid Density"
                                     message:@"Choose cover size for the Library grid."
                                     actions:actions
                                  sourceView:self.moreBtnContainer
                                  sourceRect:self.moreBtnContainer.bounds
                                       theme:self.currentTheme];
}

- (void)presentSortMenu {
    K93SortOrder cur = self.libraryViewController.sortOrder;
    __weak typeof(self) weakSelf = self;
    NSArray<NSNumber *> *orders = @[
        @(K93SortOrderRecent),
        @(K93SortOrderTitle),
        @(K93SortOrderAuthor),
        @(K93SortOrderSize)
    ];
    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    for (NSNumber *n in orders) {
        K93SortOrder ord = (K93SortOrder)n.integerValue;
        [actions addObject:[K93MenuAction actionWithTitle:k93_shellSortLabel(ord)
                                                 subtitle:nil
                                               detailText:nil
                                                 iconName:@"sort"
                                                    style:K93MenuActionStyleDefault
                                                  checked:(ord == cur)
                                                  handler:^{
            if (weakSelf.activeTab != K93ShellTabLibrary) {
                [weakSelf selectTab:K93ShellTabLibrary];
            }
            [weakSelf.libraryViewController setSortOrderAndReload:ord];
        }]];
    }
    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];
    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"Sort Library By"
                                     message:nil
                                     actions:actions
                                  sourceView:self.moreBtnContainer
                                  sourceRect:self.moreBtnContainer.bounds
                                       theme:self.currentTheme];
}

- (void)presentThemeMenu {
    __weak typeof(self) weakSelf = self;
    NSArray<K93Theme *> *themes = [K93Theme allThemes];
    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    for (K93Theme *t in themes) {
        NSString *sub = t.isDark ? @"Dark IPS" : (t.isEInk ? @"High-Contrast Matte" : @"Light Paper");
        [actions addObject:[K93MenuAction actionWithTitle:t.displayName
                                                 subtitle:sub
                                               detailText:nil
                                                 iconName:(t.isDark ? @"moon" : @"theme")
                                                    style:K93MenuActionStyleDefault
                                                  checked:(t.mode == self.currentTheme.mode)
                                                  handler:^{
            [K93Theme setSavedGlobalThemeMode:t.mode];
            [weakSelf applyTheme:t];
        }]];
    }
    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];
    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"Select Theme"
                                     message:@"Applies across Home, Library, and Reader."
                                     actions:actions
                                  sourceView:self.moreBtnContainer
                                  sourceRect:self.moreBtnContainer.bounds
                                       theme:self.currentTheme];
}

- (void)openModulesSheet {
    K93ModulesViewController *modVC = [[K93ModulesViewController alloc] initWithTheme:self.currentTheme];
    __weak typeof(self) weakSelf = self;
    modVC.onModulesChanged = ^{
        [weakSelf.libraryViewController reloadBooksFromDatabase];
        [weakSelf.homeViewController reloadHomeData];
        [weakSelf syncTopChromeState];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:modVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openStorageInspectorSheet {
    K93StorageInspectorViewController *inspector = [[K93StorageInspectorViewController alloc] initWithTheme:self.currentTheme];
    inspector.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(dismissPresentedSheet)];
    __weak typeof(self) weakSelf = self;
    inspector.onStorageChanged = ^{
        [weakSelf.libraryViewController reloadBooksFromDatabase];
        [weakSelf.homeViewController reloadHomeData];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:inspector];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openDiagnosticsSheet {
    K93DiagnosticsViewController *diag = [[K93DiagnosticsViewController alloc] initWithTheme:self.currentTheme];
    __weak typeof(self) weakSelf = self;
    diag.onCachesCleared = ^{
        [weakSelf.libraryViewController reloadBooksFromDatabase];
        [weakSelf.homeViewController reloadHomeData];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:diag];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)dismissPresentedSheet {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - K93WiFiTransferViewControllerDelegate

- (void)wifiTransferViewController:(K93WiFiTransferViewController *)controller
              serverDidChangeState:(K93WiFiServer *)server {
    (void)controller;
    (void)server;
    [self syncTopChromeState];
}

- (void)wifiTransferViewController:(K93WiFiTransferViewController *)controller
              didReceiveBookAtPath:(nullable NSString *)filePath {
    (void)controller;
    if (filePath.length > 0) {
        [[K93LibraryManager sharedManager] refreshBookAtPath:filePath];
    } else {
        [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:nil];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.libraryViewController reloadBooksFromDatabase];
        [self.homeViewController reloadHomeData];
    });
}

#pragma mark - Notifications

- (void)handleThemeChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self applyTheme:[K93Theme currentGlobalTheme]];
    });
}

- (void)handleReduceTransparencyChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self applyTheme:self.currentTheme];
    });
}

- (void)handleAudiobookSessionChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateAudioMiniBarVisibilityAndContent];
    });
}

- (void)handleModuleRegistryChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self syncTopChromeState];
    });
}

@end
