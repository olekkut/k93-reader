#import "K93AudioPlayerViewController.h"
#import "K93AudiobookDocument.h"
#import "K93Database.h"
#import "K93LibraryManager.h"
#import "K93BookCoverGenerator.h"
#import "K93Theme.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <MediaPlayer/MediaPlayer.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static NSString *const K93AudioPlaybackRateDefaultsKey = @"K93AudioPlaybackRate";

/* Weak reference to the currently active audio player for remote controls & lifecycle saves */
static __weak K93AudioPlayerViewController *gActiveAudioPlayer = nil;

@interface K93AudioPlayerViewController () <UITableViewDataSource, UITableViewDelegate>

@property (nonatomic, strong, readwrite) K93Book *book;
@property (nonatomic, assign, readwrite) BOOL isPlaying;
@property (nonatomic, assign, readwrite) float playbackRate;
@property (nonatomic, assign, readwrite) K93AudioSleepTimerMode sleepTimerMode;

@property (nonatomic, strong, nullable) K93AudiobookDocument *document;
@property (nonatomic, strong, nullable) AVPlayer *player;
@property (nonatomic, strong, nullable) AVPlayerItem *playerItem;
@property (nonatomic, strong, nullable) id timeObserver;
@property (nonatomic, assign) double currentSeconds;
@property (nonatomic, assign) double durationSeconds;
@property (nonatomic, assign) NSInteger currentChapterIndex;
@property (nonatomic, assign) BOOL isScrubbing;
@property (nonatomic, assign) NSTimeInterval lastPersistTimestamp;
@property (nonatomic, assign) BOOL wasPlayingBeforeInterruption;

/* Sleep timer state */
@property (nonatomic, strong, nullable) NSDate *sleepFireDate;
@property (nonatomic, assign) NSInteger sleepTargetChapterIndex;

/* Cached artwork for UI and lock-screen Now Playing */
@property (nonatomic, strong, nullable) UIImage *coverImage;
@property (nonatomic, strong, nullable) MPMediaItemArtwork *nowPlayingArtwork;

/* Remote command center tokens for clean removal */
@property (nonatomic, strong) NSMutableArray *remoteCommandTargets;
@property (nonatomic, assign) BOOL remoteCommandsRegistered;

/* UI components */
@property (nonatomic, strong) UIView *contentContainer;
@property (nonatomic, strong) UIView *coverShadowView;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UIButton *chapterPillButton;
@property (nonatomic, strong) UISlider *scrubberSlider;
@property (nonatomic, strong) UILabel *elapsedLabel;
@property (nonatomic, strong) UILabel *remainingLabel;
@property (nonatomic, strong) UILabel *progressMetaLabel;

@property (nonatomic, strong) UIButton *prevChapterButton;
@property (nonatomic, strong) UIButton *skipBackButton;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *skipForwardButton;
@property (nonatomic, strong) UIButton *nextChapterButton;

@property (nonatomic, strong) UIButton *speedButton;
@property (nonatomic, strong) UIButton *sleepButton;
@property (nonatomic, strong) UIButton *chaptersListButton;

/* Slide-over chapter list drawer */
@property (nonatomic, strong) UIView *drawerBackdropView;
@property (nonatomic, strong) UIView *drawerPanelView;
@property (nonatomic, strong) UILabel *drawerHeaderLabel;
@property (nonatomic, strong) UIButton *drawerCloseButton;
@property (nonatomic, strong) UITableView *chapterTableView;
@property (nonatomic, assign) BOOL drawerVisible;

@property (nonatomic, strong) UILabel *errorLabel;

@end

@implementation K93AudioPlayerViewController

+ (nullable instancetype)activePlayer {
    return gActiveAudioPlayer;
}

+ (void)configurePlaybackAudioSession {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    [session setCategory:AVAudioSessionCategoryPlayback error:&err];
}

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;

    _book = [book copy];
    _currentChapterIndex = -1;
    _sleepTargetChapterIndex = -1;
    _remoteCommandTargets = [NSMutableArray array];

    float savedRate = [[NSUserDefaults standardUserDefaults] floatForKey:K93AudioPlaybackRateDefaultsKey];
    if (savedRate >= 0.7f && savedRate <= 2.1f) {
        _playbackRate = savedRate;
    } else {
        _playbackRate = 1.0f;
    }

    return self;
}

- (void)dealloc {
    [self teardownPlayerAndObservers];
    if (gActiveAudioPlayer == self) {
        gActiveAudioPlayer = nil;
    }
}

#pragma mark - Image Helper

static UIImage *K93DownsampleAudioArtwork(NSData *data, CGFloat maxPixelSize) {
    if (data.length == 0) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (src == NULL) return nil;
    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @((NSInteger)ceil(maxPixelSize))
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (cgImg == NULL) return nil;
    UIImage *img = [UIImage imageWithCGImage:cgImg];
    CGImageRelease(cgImg);
    return img;
}

#pragma mark - View Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Audiobook";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Chapters"
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(toggleChapterDrawer)];

    [self buildUI];
    [self applyTheme];
    [self loadAudiobookAndPreparePlayer];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleThemeChanged:)
                                                 name:K93ThemeDidChangeNotification
                                               object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    gActiveAudioPlayer = self;
    [self registerRemoteCommands];
    [self applyTheme];
    [self updateNowPlayingInfo];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [[UIApplication sharedApplication] beginReceivingRemoteControlEvents];
    [self becomeFirstResponder];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self persistCurrentProgress];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) {
        [self pausePlaybackAndSave:YES];
        [self unregisterRemoteCommands];
        [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
        if (gActiveAudioPlayer == self) {
            gActiveAudioPlayer = nil;
        }
    }
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return [K93Theme currentGlobalTheme].statusBarStyle;
}

#pragma mark - UI Construction

- (UIButton *)makeSecondaryPillButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    btn.layer.cornerRadius = 8.0;
    btn.layer.borderWidth = 1.0;
    btn.contentEdgeInsets = UIEdgeInsetsMake(8.0, 12.0, 8.0, 12.0);
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (UIButton *)makeTransportButtonWithTitle:(NSString *)title fontSize:(CGFloat)fontSize action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightSemibold];
    btn.layer.cornerRadius = 10.0;
    btn.layer.borderWidth = 1.0;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)buildUI {
    self.contentContainer = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.contentContainer];

    self.coverShadowView = [[UIView alloc] initWithFrame:CGRectZero];
    self.coverShadowView.layer.shadowColor = [UIColor blackColor].CGColor;
    self.coverShadowView.layer.shadowOpacity = 0.16f;
    self.coverShadowView.layer.shadowOffset = CGSizeMake(0.0, 6.0);
    self.coverShadowView.layer.shadowRadius = 14.0;
    [self.contentContainer addSubview:self.coverShadowView];

    self.coverImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.coverImageView.contentMode = UIViewContentModeScaleAspectFill;
    self.coverImageView.clipsToBounds = YES;
    self.coverImageView.layer.cornerRadius = 12.0;
    self.coverImageView.layer.borderWidth = 1.0;
    [self.coverShadowView addSubview:self.coverImageView];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightBold];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.numberOfLines = 2;
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.contentContainer addSubview:self.titleLabel];

    self.authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.authorLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    self.authorLabel.textAlignment = NSTextAlignmentCenter;
    self.authorLabel.numberOfLines = 1;
    self.authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.contentContainer addSubview:self.authorLabel];

    self.chapterPillButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.chapterPillButton.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    self.chapterPillButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.chapterPillButton.layer.cornerRadius = 8.0;
    self.chapterPillButton.layer.borderWidth = 1.0;
    self.chapterPillButton.contentEdgeInsets = UIEdgeInsetsMake(6.0, 14.0, 6.0, 14.0);
    [self.chapterPillButton addTarget:self action:@selector(toggleChapterDrawer) forControlEvents:UIControlEventTouchUpInside];
    [self.contentContainer addSubview:self.chapterPillButton];

    self.scrubberSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.scrubberSlider.minimumValue = 0.0f;
    self.scrubberSlider.maximumValue = 1.0f;
    self.scrubberSlider.value = 0.0f;
    self.scrubberSlider.continuous = YES;
    [self.scrubberSlider addTarget:self action:@selector(scrubberTouchDown:) forControlEvents:UIControlEventTouchDown];
    [self.scrubberSlider addTarget:self action:@selector(scrubberValueChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrubberSlider addTarget:self action:@selector(scrubberTouchUp:) forControlEvents:UIControlEventTouchUpInside];
    [self.scrubberSlider addTarget:self action:@selector(scrubberTouchUp:) forControlEvents:UIControlEventTouchUpOutside];
    [self.scrubberSlider addTarget:self action:@selector(scrubberTouchUp:) forControlEvents:UIControlEventTouchCancel];
    [self.contentContainer addSubview:self.scrubberSlider];

    self.elapsedLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.elapsedLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:12.0] ?: [UIFont systemFontOfSize:12.0];
    self.elapsedLabel.textAlignment = NSTextAlignmentLeft;
    self.elapsedLabel.text = @"0:00";
    [self.contentContainer addSubview:self.elapsedLabel];

    self.progressMetaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.progressMetaLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    self.progressMetaLabel.textAlignment = NSTextAlignmentCenter;
    self.progressMetaLabel.text = @"0%";
    [self.contentContainer addSubview:self.progressMetaLabel];

    self.remainingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.remainingLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:12.0] ?: [UIFont systemFontOfSize:12.0];
    self.remainingLabel.textAlignment = NSTextAlignmentRight;
    self.remainingLabel.text = @"-0:00";
    [self.contentContainer addSubview:self.remainingLabel];

    self.prevChapterButton = [self makeTransportButtonWithTitle:@"Prev" fontSize:13.0 action:@selector(previousChapterTapped)];
    self.skipBackButton = [self makeTransportButtonWithTitle:@"-15s" fontSize:15.0 action:@selector(skipBackTapped)];

    self.playPauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.playPauseButton setTitle:@"Play" forState:UIControlStateNormal];
    self.playPauseButton.titleLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBold];
    self.playPauseButton.layer.cornerRadius = 32.0;
    [self.playPauseButton addTarget:self action:@selector(playPauseTapped) forControlEvents:UIControlEventTouchUpInside];

    self.skipForwardButton = [self makeTransportButtonWithTitle:@"+30s" fontSize:15.0 action:@selector(skipForwardTapped)];
    self.nextChapterButton = [self makeTransportButtonWithTitle:@"Next" fontSize:13.0 action:@selector(nextChapterTapped)];

    [self.contentContainer addSubview:self.prevChapterButton];
    [self.contentContainer addSubview:self.skipBackButton];
    [self.contentContainer addSubview:self.playPauseButton];
    [self.contentContainer addSubview:self.skipForwardButton];
    [self.contentContainer addSubview:self.nextChapterButton];

    self.speedButton = [self makeSecondaryPillButtonWithTitle:@"Speed: 1.0x" action:@selector(speedButtonTapped:)];
    self.sleepButton = [self makeSecondaryPillButtonWithTitle:@"Sleep: Off" action:@selector(sleepButtonTapped:)];
    self.chaptersListButton = [self makeSecondaryPillButtonWithTitle:@"Chapters" action:@selector(toggleChapterDrawer)];

    [self.contentContainer addSubview:self.speedButton];
    [self.contentContainer addSubview:self.sleepButton];
    [self.contentContainer addSubview:self.chaptersListButton];

    self.errorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.errorLabel.font = [UIFont systemFontOfSize:14.0];
    self.errorLabel.textAlignment = NSTextAlignmentCenter;
    self.errorLabel.numberOfLines = 0;
    self.errorLabel.hidden = YES;
    [self.contentContainer addSubview:self.errorLabel];

    /* Slide-over Chapter Drawer */
    self.drawerBackdropView = [[UIView alloc] initWithFrame:CGRectZero];
    self.drawerBackdropView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    self.drawerBackdropView.alpha = 0.0;
    self.drawerBackdropView.hidden = YES;
    UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hideChapterDrawer)];
    [self.drawerBackdropView addGestureRecognizer:dismissTap];
    [self.view addSubview:self.drawerBackdropView];

    self.drawerPanelView = [[UIView alloc] initWithFrame:CGRectZero];
    self.drawerPanelView.layer.borderWidth = 1.0;
    self.drawerPanelView.hidden = YES;
    [self.view addSubview:self.drawerPanelView];

    self.drawerHeaderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.drawerHeaderLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    self.drawerHeaderLabel.text = @"Chapters";
    [self.drawerPanelView addSubview:self.drawerHeaderLabel];

    self.drawerCloseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.drawerCloseButton setTitle:@"Close" forState:UIControlStateNormal];
    self.drawerCloseButton.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    [self.drawerCloseButton addTarget:self action:@selector(hideChapterDrawer) forControlEvents:UIControlEventTouchUpInside];
    [self.drawerPanelView addSubview:self.drawerCloseButton];

    self.chapterTableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.chapterTableView.dataSource = self;
    self.chapterTableView.delegate = self;
    self.chapterTableView.rowHeight = 52.0;
    self.chapterTableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.drawerPanelView addSubview:self.chapterTableView];
}

- (void)handleThemeChanged:(NSNotification *)note {
    (void)note;
    [self applyTheme];
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme currentGlobalTheme];
    self.view.backgroundColor = theme.libraryBackgroundColor;
    self.contentContainer.backgroundColor = [UIColor clearColor];

    self.coverImageView.layer.borderColor = theme.borderColor.CGColor;
    self.coverImageView.backgroundColor = theme.surfaceColor;

    self.titleLabel.textColor = theme.textColor;
    self.authorLabel.textColor = theme.secondaryTextColor;

    self.chapterPillButton.backgroundColor = theme.libraryCardColor;
    self.chapterPillButton.layer.borderColor = theme.borderColor.CGColor;
    [self.chapterPillButton setTitleColor:theme.textColor forState:UIControlStateNormal];

    self.scrubberSlider.minimumTrackTintColor = theme.accentColor;
    self.scrubberSlider.maximumTrackTintColor = theme.progressTrackColor;

    self.elapsedLabel.textColor = theme.secondaryTextColor;
    self.remainingLabel.textColor = theme.secondaryTextColor;
    self.progressMetaLabel.textColor = theme.secondaryTextColor;

    NSArray<UIButton *> *transportBtns = @[self.prevChapterButton, self.skipBackButton, self.skipForwardButton, self.nextChapterButton];
    for (UIButton *b in transportBtns) {
        b.backgroundColor = theme.libraryCardColor;
        b.layer.borderColor = theme.borderColor.CGColor;
        [b setTitleColor:theme.textColor forState:UIControlStateNormal];
        [b setTitleColor:theme.borderColor forState:UIControlStateDisabled];
    }

    self.playPauseButton.backgroundColor = theme.accentColor;
    [self.playPauseButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];

    NSArray<UIButton *> *secondaryBtns = @[self.speedButton, self.sleepButton, self.chaptersListButton];
    for (UIButton *b in secondaryBtns) {
        b.backgroundColor = theme.libraryCardColor;
        b.layer.borderColor = theme.borderColor.CGColor;
        [b setTitleColor:theme.textColor forState:UIControlStateNormal];
    }

    self.errorLabel.textColor = [UIColor colorWithRed:0.78 green:0.20 blue:0.18 alpha:1.0];

    self.drawerPanelView.backgroundColor = theme.libraryCardColor;
    self.drawerPanelView.layer.borderColor = theme.borderColor.CGColor;
    self.drawerHeaderLabel.textColor = theme.textColor;
    [self.drawerCloseButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
    self.chapterTableView.backgroundColor = theme.libraryCardColor;
    self.chapterTableView.separatorColor = theme.borderColor;
    [self.chapterTableView reloadData];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGRect bounds = self.view.bounds;
    CGFloat topInset = self.topLayoutGuide.length;
    CGFloat safeW = bounds.size.width;
    CGFloat safeH = bounds.size.height - topInset;
    BOOL isLandscape = (safeW > safeH && safeW >= 700.0);

    self.contentContainer.frame = CGRectMake(0.0, topInset, safeW, safeH);

    if (isLandscape) {
        /* Two-column calm studio layout for landscape iPad */
        CGFloat padX = 44.0;
        CGFloat colGap = 40.0;
        CGFloat coverSide = floor(fmin(320.0, fmin(safeH - 96.0, safeW * 0.36)));
        CGFloat leftX = padX;
        CGFloat coverY = floor((safeH - coverSide) * 0.5);
        self.coverShadowView.frame = CGRectMake(leftX, coverY, coverSide, coverSide);
        self.coverImageView.frame = self.coverShadowView.bounds;

        CGFloat rightX = leftX + coverSide + colGap;
        CGFloat rightW = safeW - rightX - padX;
        CGFloat blockH = 320.0;
        CGFloat y = floor((safeH - blockH) * 0.5);
        if (y < 24.0) y = 24.0;

        self.titleLabel.textAlignment = NSTextAlignmentLeft;
        self.authorLabel.textAlignment = NSTextAlignmentLeft;

        self.titleLabel.frame = CGRectMake(rightX, y, rightW, 54.0);
        y += 58.0;
        self.authorLabel.frame = CGRectMake(rightX, y, rightW, 22.0);
        y += 32.0;
        self.chapterPillButton.frame = CGRectMake(rightX, y, rightW, 34.0);
        y += 48.0;

        self.scrubberSlider.frame = CGRectMake(rightX, y, rightW, 32.0);
        y += 32.0;
        self.elapsedLabel.frame = CGRectMake(rightX, y, 90.0, 18.0);
        self.remainingLabel.frame = CGRectMake(rightX + rightW - 90.0, y, 90.0, 18.0);
        self.progressMetaLabel.frame = CGRectMake(rightX + 92.0, y, rightW - 184.0, 18.0);
        y += 34.0;

        [self layoutTransportRowInRect:CGRectMake(rightX, y, rightW, 64.0)];
        y += 82.0;
        [self layoutSecondaryRowInRect:CGRectMake(rightX, y, rightW, 38.0)];

        self.errorLabel.frame = CGRectMake(rightX, y + 48.0, rightW, 44.0);
    } else {
        /* Centered vertical layout for portrait iPad */
        CGFloat maxW = fmin(520.0, safeW - 48.0);
        CGFloat x = floor((safeW - maxW) * 0.5);
        CGFloat coverSide = floor(fmin(300.0, fmin(maxW * 0.72, safeH * 0.34)));

        self.titleLabel.textAlignment = NSTextAlignmentCenter;
        self.authorLabel.textAlignment = NSTextAlignmentCenter;

        CGFloat totalBlockH = coverSide + 360.0;
        CGFloat y = floor(fmax(24.0, (safeH - totalBlockH) * 0.42));

        self.coverShadowView.frame = CGRectMake(floor((safeW - coverSide) * 0.5), y, coverSide, coverSide);
        self.coverImageView.frame = self.coverShadowView.bounds;
        y += coverSide + 24.0;

        self.titleLabel.frame = CGRectMake(x, y, maxW, 56.0);
        y += 58.0;
        self.authorLabel.frame = CGRectMake(x, y, maxW, 22.0);
        y += 30.0;

        CGFloat pillW = fmin(maxW, 360.0);
        self.chapterPillButton.frame = CGRectMake(floor((safeW - pillW) * 0.5), y, pillW, 34.0);
        y += 50.0;

        self.scrubberSlider.frame = CGRectMake(x, y, maxW, 32.0);
        y += 32.0;
        self.elapsedLabel.frame = CGRectMake(x, y, 96.0, 18.0);
        self.remainingLabel.frame = CGRectMake(x + maxW - 96.0, y, 96.0, 18.0);
        self.progressMetaLabel.frame = CGRectMake(x + 98.0, y, maxW - 196.0, 18.0);
        y += 38.0;

        [self layoutTransportRowInRect:CGRectMake(x, y, maxW, 64.0)];
        y += 84.0;
        [self layoutSecondaryRowInRect:CGRectMake(x, y, maxW, 38.0)];

        self.errorLabel.frame = CGRectMake(x, y + 48.0, maxW, 44.0);
    }

    /* Drawer layout */
    self.drawerBackdropView.frame = bounds;
    CGFloat drawerW = fmin(360.0, floor(bounds.size.width * 0.78));
    CGFloat drawerX = self.drawerVisible ? (bounds.size.width - drawerW) : bounds.size.width;
    self.drawerPanelView.frame = CGRectMake(drawerX, topInset, drawerW, safeH);
    self.drawerHeaderLabel.frame = CGRectMake(16.0, 12.0, drawerW - 96.0, 32.0);
    self.drawerCloseButton.frame = CGRectMake(drawerW - 76.0, 12.0, 64.0, 32.0);
    self.chapterTableView.frame = CGRectMake(0.0, 52.0, drawerW, safeH - 52.0);
}

- (void)layoutTransportRowInRect:(CGRect)rect {
    CGFloat centerX = CGRectGetMidX(rect);
    CGFloat centerY = CGRectGetMidY(rect);
    CGFloat playW = 112.0;
    CGFloat playH = 64.0;
    CGFloat skipW = 72.0;
    CGFloat skipH = 48.0;
    CGFloat chapW = 58.0;
    CGFloat chapH = 42.0;
    CGFloat gap = 12.0;

    if (rect.size.width < 410.0) {
        playW = 92.0;
        skipW = 60.0;
        chapW = 48.0;
        gap = 8.0;
    }

    self.playPauseButton.frame = CGRectMake(floor(centerX - playW * 0.5), floor(centerY - playH * 0.5), playW, playH);
    self.playPauseButton.layer.cornerRadius = floor(playH * 0.5);

    self.skipBackButton.frame = CGRectMake(CGRectGetMinX(self.playPauseButton.frame) - gap - skipW,
                                           floor(centerY - skipH * 0.5), skipW, skipH);
    self.prevChapterButton.frame = CGRectMake(CGRectGetMinX(self.skipBackButton.frame) - gap - chapW,
                                              floor(centerY - chapH * 0.5), chapW, chapH);

    self.skipForwardButton.frame = CGRectMake(CGRectGetMaxX(self.playPauseButton.frame) + gap,
                                              floor(centerY - skipH * 0.5), skipW, skipH);
    self.nextChapterButton.frame = CGRectMake(CGRectGetMaxX(self.skipForwardButton.frame) + gap,
                                              floor(centerY - chapH * 0.5), chapW, chapH);
}

- (void)layoutSecondaryRowInRect:(CGRect)rect {
    CGFloat gap = 10.0;
    CGFloat btnW = floor((rect.size.width - gap * 2.0) / 3.0);
    CGFloat h = rect.size.height;
    self.speedButton.frame = CGRectMake(rect.origin.x, rect.origin.y, btnW, h);
    self.sleepButton.frame = CGRectMake(rect.origin.x + btnW + gap, rect.origin.y, btnW, h);
    self.chaptersListButton.frame = CGRectMake(rect.origin.x + (btnW + gap) * 2.0, rect.origin.y, btnW, h);
}

#pragma mark - Audiobook Loading & AVPlayer Setup

- (void)loadAudiobookAndPreparePlayer {
    NSString *path = self.book.filePath;
    K93AudiobookDocument *doc = [[K93AudiobookDocument alloc] initWithFilePath:path loadArtwork:YES];
    if (!doc) {
        self.errorLabel.text = @"Unable to open audiobook file.";
        self.errorLabel.hidden = NO;
        self.titleLabel.text = self.book.title.length > 0 ? self.book.title : @"Audiobook";
        self.authorLabel.text = self.book.author ?: @"";
        self.playPauseButton.enabled = NO;
        return;
    }

    self.document = doc;
    self.durationSeconds = (doc.durationSeconds > 0.0) ? doc.durationSeconds : self.book.durationSeconds;

    if (doc.title.length > 0 && self.book.title.length == 0) {
        self.book.title = doc.title;
    }
    if (doc.author.length > 0 && self.book.author.length == 0) {
        self.book.author = doc.author;
    }

    self.titleLabel.text = self.book.title.length > 0 ? self.book.title : doc.title;
    self.authorLabel.text = self.book.author.length > 0 ? self.book.author : (doc.author.length > 0 ? doc.author : K93BookFormatBadgeTitle(self.book.format));

    /* Cover art: embedded downsampled artwork -> cached library cover -> clean typographic fallback */
    UIImage *art = nil;
    if (doc.artworkData.length > 0) {
        art = K93DownsampleAudioArtwork(doc.artworkData, 512.0);
    }
    if (!art) {
        art = [[K93LibraryManager sharedManager] coverImageForBook:self.book targetSize:CGSizeMake(320.0, 320.0)];
    }
    if (!art) {
        art = [[K93BookCoverGenerator sharedGenerator] coverImageForBook:self.book size:CGSizeMake(320.0, 320.0)];
    }
    self.coverImage = art;
    self.coverImageView.image = art;
    if (art) {
        self.nowPlayingArtwork = [[MPMediaItemArtwork alloc] initWithImage:art];
    }

    /* Restore saved playback position from SQLite v3 */
    double savedPos = self.book.lastPositionSeconds;
    double savedDur = self.book.durationSeconds;
    if (self.book.bookId > 0) {
        double dbPos = 0.0;
        double dbDur = 0.0;
        if ([[K93Database sharedDatabase] readAudiobookPosition:&dbPos duration:&dbDur forBookId:self.book.bookId]) {
            if (dbPos > 0.0) savedPos = dbPos;
            if (self.durationSeconds <= 0.0 && dbDur > 0.0) self.durationSeconds = dbDur;
        }
        if (self.durationSeconds > 0.0 && fabs(savedDur - self.durationSeconds) > 1.0) {
            [[K93Database sharedDatabase] updateAudiobookDuration:self.durationSeconds forBookId:self.book.bookId];
        }
    }
    if (self.durationSeconds > 0.0 && savedPos >= self.durationSeconds - 2.0) {
        savedPos = 0.0;
    }
    self.currentSeconds = fmax(0.0, savedPos);

    /* Configure AVPlayer */
    self.playerItem = [AVPlayerItem playerItemWithAsset:doc.asset];
    self.playerItem.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmTimeDomain;
    self.player = [AVPlayer playerWithPlayerItem:self.playerItem];

    if (self.currentSeconds > 0.5) {
        CMTime target = CMTimeMakeWithSeconds(self.currentSeconds, 600);
        [self.player seekToTime:target toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }

    __weak typeof(self) weakSelf = self;
    CMTime interval = CMTimeMakeWithSeconds(0.5, NSEC_PER_SEC);
    self.timeObserver = [self.player addPeriodicTimeObserverForInterval:interval
                                                                  queue:dispatch_get_main_queue()
                                                             usingBlock:^(CMTime time) {
        [weakSelf handlePeriodicTimeUpdate:time];
    }];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handlePlaybackDidReachEnd:)
                                                 name:AVPlayerItemDidPlayToEndTimeNotification
                                               object:self.playerItem];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAudioSessionInterruption:)
                                                 name:AVAudioSessionInterruptionNotification
                                               object:[AVAudioSession sharedInstance]];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAudioRouteChange:)
                                                 name:AVAudioSessionRouteChangeNotification
                                               object:[AVAudioSession sharedInstance]];

    BOOL hasChapters = (doc.chapters.count > 0);
    self.prevChapterButton.enabled = hasChapters;
    self.nextChapterButton.enabled = hasChapters;
    self.navigationItem.rightBarButtonItem.enabled = hasChapters;

    if (hasChapters) {
        NSString *chapBtnTitle = [NSString stringWithFormat:@"Chapters (%lu)", (unsigned long)doc.chapters.count];
        [self.chaptersListButton setTitle:chapBtnTitle forState:UIControlStateNormal];
        self.drawerHeaderLabel.text = chapBtnTitle;
    } else {
        [self.chaptersListButton setTitle:@"No Chapters" forState:UIControlStateNormal];
        self.chaptersListButton.enabled = NO;
    }

    [self updateSpeedButtonTitle];
    [self updateSleepButtonTitle];
    [self updateTimeAndChapterUIWithSeconds:self.currentSeconds];
    [self.chapterTableView reloadData];
    [self updateNowPlayingInfo];
}

- (void)teardownPlayerAndObservers {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (self.timeObserver && self.player) {
        [self.player removeTimeObserver:self.timeObserver];
        self.timeObserver = nil;
    }
    [self.player pause];
    self.player = nil;
    self.playerItem = nil;
    [self unregisterRemoteCommands];
}

#pragma mark - Playback Controls

- (void)startPlayback {
    if (!self.player) return;

    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    [session setCategory:AVAudioSessionCategoryPlayback error:&err];
    [session setActive:YES error:&err];

    self.isPlaying = YES;
    self.player.rate = self.playbackRate;
    [self.playPauseButton setTitle:@"Pause" forState:UIControlStateNormal];
    [self updateNowPlayingInfo];
}

- (void)pausePlaybackAndSave:(BOOL)shouldSave {
    if (!self.player) return;
    [self.player pause];
    self.isPlaying = NO;
    [self.playPauseButton setTitle:@"Play" forState:UIControlStateNormal];
    [self updateNowPlayingInfo];
    if (shouldSave) {
        [self persistCurrentProgress];
    }
}

- (void)playPauseTapped {
    if (self.isPlaying) {
        [self pausePlaybackAndSave:YES];
    } else {
        [self startPlayback];
    }
}

- (void)seekToSeconds:(double)targetSeconds persist:(BOOL)shouldPersist {
    if (!self.player) return;
    double dur = self.durationSeconds;
    if (targetSeconds < 0.0) targetSeconds = 0.0;
    if (dur > 0.0 && targetSeconds > dur) targetSeconds = dur;

    self.currentSeconds = targetSeconds;
    CMTime cm = CMTimeMakeWithSeconds(targetSeconds, 600);
    __weak typeof(self) weakSelf = self;
    [self.player seekToTime:cm toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL finished) {
        (void)finished;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf updateTimeAndChapterUIWithSeconds:targetSeconds];
            [weakSelf updateNowPlayingInfo];
            if (shouldPersist) {
                [weakSelf persistCurrentProgress];
            }
        });
    }];
    [self updateTimeAndChapterUIWithSeconds:targetSeconds];
}

- (void)skipBackTapped {
    [self seekToSeconds:(self.currentSeconds - 15.0) persist:YES];
}

- (void)skipForwardTapped {
    [self seekToSeconds:(self.currentSeconds + 30.0) persist:YES];
}

- (void)previousChapterTapped {
    NSArray<K93AudioChapter *> *chs = self.document.chapters;
    if (chs.count == 0) return;

    NSInteger curIdx = [self.document chapterIndexAtTime:self.currentSeconds];
    if (curIdx < 0) curIdx = 0;
    K93AudioChapter *curChap = chs[(NSUInteger)curIdx];
    /* If more than 4s into current chapter, restart current chapter; otherwise go to previous chapter */
    if (self.currentSeconds - curChap.startSeconds > 4.0 || curIdx == 0) {
        [self seekToSeconds:curChap.startSeconds persist:YES];
    } else {
        K93AudioChapter *prevChap = chs[(NSUInteger)(curIdx - 1)];
        [self seekToSeconds:prevChap.startSeconds persist:YES];
    }
}

- (void)nextChapterTapped {
    NSArray<K93AudioChapter *> *chs = self.document.chapters;
    if (chs.count == 0) return;

    NSInteger curIdx = [self.document chapterIndexAtTime:self.currentSeconds];
    if (curIdx < 0) curIdx = 0;
    if ((NSUInteger)(curIdx + 1) < chs.count) {
        K93AudioChapter *nextChap = chs[(NSUInteger)(curIdx + 1)];
        [self seekToSeconds:nextChap.startSeconds persist:YES];
    }
}

#pragma mark - Scrubber Events

- (void)scrubberTouchDown:(UISlider *)sender {
    (void)sender;
    self.isScrubbing = YES;
}

- (void)scrubberValueChanged:(UISlider *)sender {
    double secs = (double)sender.value * self.durationSeconds;
    [self updateTimeAndChapterUIWithSeconds:secs];
}

- (void)scrubberTouchUp:(UISlider *)sender {
    double secs = (double)sender.value * self.durationSeconds;
    self.isScrubbing = NO;
    [self seekToSeconds:secs persist:YES];
}

#pragma mark - Speed & Sleep Timer

- (void)updateSpeedButtonTitle {
    NSString *title = [NSString stringWithFormat:@"Speed: %.2gx", self.playbackRate];
    [self.speedButton setTitle:title forState:UIControlStateNormal];
}

- (void)speedButtonTapped:(UIButton *)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Playback Speed"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSNumber *> *rates = @[@0.75f, @1.0f, @1.25f, @1.5f, @2.0f];
    for (NSNumber *r in rates) {
        float val = r.floatValue;
        NSString *label = [NSString stringWithFormat:@"%.2gx%@",
                           val, (fabsf(val - self.playbackRate) < 0.01f) ? @" (Current)" : @""];
        [sheet addAction:[UIAlertAction actionWithTitle:label
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            (void)action;
            self.playbackRate = val;
            [[NSUserDefaults standardUserDefaults] setFloat:val forKey:K93AudioPlaybackRateDefaultsKey];
            if (self.isPlaying && self.player) {
                self.player.rate = val;
            }
            [self updateSpeedButtonTitle];
            [self updateNowPlayingInfo];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = sender;
    sheet.popoverPresentationController.sourceRect = sender.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)setSleepMode:(K93AudioSleepTimerMode)mode {
    self.sleepTimerMode = mode;
    self.sleepFireDate = nil;
    self.sleepTargetChapterIndex = -1;

    switch (mode) {
        case K93AudioSleepTimerOff:
            break;
        case K93AudioSleepTimer15Min:
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:(15.0 * 60.0)];
            break;
        case K93AudioSleepTimer30Min:
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:(30.0 * 60.0)];
            break;
        case K93AudioSleepTimer60Min:
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:(60.0 * 60.0)];
            break;
        case K93AudioSleepTimerEndOfChapter:
            self.sleepTargetChapterIndex = self.currentChapterIndex;
            break;
    }
    [self updateSleepButtonTitle];
}

- (void)updateSleepButtonTitle {
    NSString *title = @"Sleep: Off";
    if (self.sleepTimerMode == K93AudioSleepTimerEndOfChapter) {
        title = @"Sleep: Chapter";
    } else if (self.sleepFireDate != nil) {
        NSTimeInterval rem = [self.sleepFireDate timeIntervalSinceNow];
        if (rem < 0.0) rem = 0.0;
        title = [NSString stringWithFormat:@"Sleep: %@", K93FormatDurationSeconds(rem)];
    }
    [self.sleepButton setTitle:title forState:UIControlStateNormal];
}

- (void)sleepButtonTapped:(UIButton *)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Sleep Timer"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Off" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [self setSleepMode:K93AudioSleepTimerOff];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"15 minutes" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [self setSleepMode:K93AudioSleepTimer15Min];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"30 minutes" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [self setSleepMode:K93AudioSleepTimer30Min];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"60 minutes" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [self setSleepMode:K93AudioSleepTimer60Min];
    }]];
    if (self.document.chapters.count > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"End of current chapter" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            [self setSleepMode:K93AudioSleepTimerEndOfChapter];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = sender;
    sheet.popoverPresentationController.sourceRect = sender.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - Periodic Updates & Notifications

- (void)handlePeriodicTimeUpdate:(CMTime)time {
    if (!CMTIME_IS_VALID(time) || CMTIME_IS_INDEFINITE(time)) return;
    double secs = CMTimeGetSeconds(time);
    if (isnan(secs) || isinf(secs) || secs < 0.0) return;

    /* Update duration once AVPlayerItem resolves precise duration if initially 0 */
    if (self.durationSeconds <= 0.0 && self.playerItem) {
        CMTime itemDur = self.playerItem.duration;
        if (CMTIME_IS_VALID(itemDur) && !CMTIME_IS_INDEFINITE(itemDur)) {
            double d = CMTimeGetSeconds(itemDur);
            if (!isnan(d) && !isinf(d) && d > 0.0) {
                self.durationSeconds = d;
            }
        }
    }

    self.currentSeconds = secs;
    NSInteger prevChapter = self.currentChapterIndex;

    if (!self.isScrubbing) {
        [self updateTimeAndChapterUIWithSeconds:secs];
    }

    /* Check chapter change */
    if (self.currentChapterIndex != prevChapter && prevChapter >= 0) {
        if (self.sleepTimerMode == K93AudioSleepTimerEndOfChapter &&
            self.sleepTargetChapterIndex >= 0 &&
            self.currentChapterIndex != self.sleepTargetChapterIndex) {
            [self setSleepMode:K93AudioSleepTimerOff];
            [self pausePlaybackAndSave:YES];
            return;
        }
        [self persistCurrentProgress];
        [self updateNowPlayingInfo];
    }

    /* Check timed sleep timer */
    if (self.sleepFireDate != nil) {
        if ([[NSDate date] compare:self.sleepFireDate] != NSOrderedAscending) {
            [self setSleepMode:K93AudioSleepTimerOff];
            [self pausePlaybackAndSave:YES];
            return;
        }
        [self updateSleepButtonTitle];
    }

    /* Persist every 10 seconds while playing */
    if (self.isPlaying) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - self.lastPersistTimestamp >= 10.0) {
            [self persistCurrentProgress];
        }
    }
}

- (void)updateTimeAndChapterUIWithSeconds:(double)seconds {
    double dur = self.durationSeconds;
    double clamped = fmax(0.0, (dur > 0.0) ? fmin(seconds, dur) : seconds);
    double rem = (dur > clamped) ? (dur - clamped) : 0.0;
    double pct = (dur > 0.0) ? (clamped / dur) : 0.0;

    if (!self.isScrubbing) {
        self.scrubberSlider.value = (float)pct;
    }
    self.elapsedLabel.text = K93FormatDurationSeconds(clamped);
    self.remainingLabel.text = [NSString stringWithFormat:@"-%@", K93FormatDurationSeconds(rem)];
    self.progressMetaLabel.text = [NSString stringWithFormat:@"%.0f%% / %@",
                                   pct * 100.0, K93FormatDurationSeconds(dur)];

    NSInteger chapIdx = [self.document chapterIndexAtTime:clamped];
    BOOL chapterChanged = (chapIdx != self.currentChapterIndex);
    self.currentChapterIndex = chapIdx;

    if (chapIdx >= 0 && (NSUInteger)chapIdx < self.document.chapters.count) {
        K93AudioChapter *ch = self.document.chapters[(NSUInteger)chapIdx];
        NSString *pill = [NSString stringWithFormat:@"%ld/%lu: %@",
                          (long)(chapIdx + 1),
                          (unsigned long)self.document.chapters.count,
                          ch.title ?: @"Chapter"];
        [self.chapterPillButton setTitle:pill forState:UIControlStateNormal];
    } else {
        [self.chapterPillButton setTitle:@"Full Audiobook" forState:UIControlStateNormal];
    }

    if (chapterChanged && self.drawerVisible) {
        [self.chapterTableView reloadData];
    }
}

- (void)handlePlaybackDidReachEnd:(NSNotification *)note {
    (void)note;
    self.isPlaying = NO;
    self.currentSeconds = self.durationSeconds;
    [self.playPauseButton setTitle:@"Play" forState:UIControlStateNormal];
    [self updateTimeAndChapterUIWithSeconds:self.durationSeconds];
    [self persistCurrentProgress];
    [self updateNowPlayingInfo];
}

- (void)handleAudioSessionInterruption:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    NSUInteger type = [info[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    if (type == AVAudioSessionInterruptionTypeBegan) {
        self.wasPlayingBeforeInterruption = self.isPlaying;
        [self pausePlaybackAndSave:YES];
    } else if (type == AVAudioSessionInterruptionTypeEnded) {
        NSUInteger options = [info[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue];
        if (self.wasPlayingBeforeInterruption && (options & AVAudioSessionInterruptionOptionShouldResume)) {
            [self startPlayback];
        }
        self.wasPlayingBeforeInterruption = NO;
    }
}

- (void)handleAudioRouteChange:(NSNotification *)note {
    NSUInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
    if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.isPlaying) {
                [self pausePlaybackAndSave:YES];
            }
        });
    }
}

#pragma mark - SQLite Progress Persistence

- (void)persistCurrentProgress {
    self.lastPersistTimestamp = [NSDate timeIntervalSinceReferenceDate];

    double pos = self.currentSeconds;
    double dur = self.durationSeconds;
    double prog = (dur > 0.0) ? fmin(1.0, fmax(0.0, pos / dur)) : 0.0;
    NSInteger chap = (self.currentChapterIndex >= 0) ? self.currentChapterIndex : 0;

    self.book.lastPositionSeconds = pos;
    self.book.durationSeconds = dur;
    self.book.currentChapter = chap;
    self.book.progress = prog;

    if (self.book.bookId > 0) {
        [[K93Database sharedDatabase] updateAudiobookPosition:pos
                                                     duration:dur
                                               currentChapter:chap
                                                     progress:prog
                                                    forBookId:self.book.bookId];
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                                object:nil];
        });
    }
}

#pragma mark - Lock-Screen Now Playing & Remote Controls

- (void)updateNowPlayingInfo {
    if (!self.document) return;

    NSMutableDictionary<NSString *, id> *info = [NSMutableDictionary dictionary];
    NSString *bookTitle = self.book.title.length > 0 ? self.book.title : self.document.title;
    NSString *trackTitle = bookTitle ?: @"Audiobook";

    if (self.currentChapterIndex >= 0 && (NSUInteger)self.currentChapterIndex < self.document.chapters.count) {
        K93AudioChapter *ch = self.document.chapters[(NSUInteger)self.currentChapterIndex];
        if (ch.title.length > 0) {
            trackTitle = ch.title;
        }
        info[MPNowPlayingInfoPropertyChapterNumber] = @((NSUInteger)self.currentChapterIndex);
        info[MPNowPlayingInfoPropertyChapterCount] = @(self.document.chapters.count);
    }

    info[MPMediaItemPropertyTitle] = trackTitle;
    if (bookTitle.length > 0) {
        info[MPMediaItemPropertyAlbumTitle] = bookTitle;
    }
    if (self.book.author.length > 0) {
        info[MPMediaItemPropertyArtist] = self.book.author;
    }
    if (self.durationSeconds > 0.0) {
        info[MPMediaItemPropertyPlaybackDuration] = @(self.durationSeconds);
    }
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(self.currentSeconds);
    info[MPNowPlayingInfoPropertyPlaybackRate] = @(self.isPlaying ? (double)self.playbackRate : 0.0);
    info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = @((double)self.playbackRate);
    if (self.nowPlayingArtwork) {
        info[MPMediaItemPropertyArtwork] = self.nowPlayingArtwork;
    }

    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
}

- (void)registerRemoteCommands {
    if (self.remoteCommandsRegistered) return;
    MPRemoteCommandCenter *cc = [MPRemoteCommandCenter sharedCommandCenter];
    if (!cc) return;

    __weak typeof(self) weakSelf = self;

    cc.playCommand.enabled = YES;
    id t1 = [cc.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf startPlayback];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.pauseCommand.enabled = YES;
    id t2 = [cc.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf pausePlaybackAndSave:YES];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.togglePlayPauseCommand.enabled = YES;
    id t3 = [cc.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf playPauseTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.skipBackwardCommand.enabled = YES;
    cc.skipBackwardCommand.preferredIntervals = @[@15];
    id t4 = [cc.skipBackwardCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        double interval = 15.0;
        if ([event isKindOfClass:[MPSkipIntervalCommandEvent class]]) {
            interval = ((MPSkipIntervalCommandEvent *)event).interval;
        }
        [weakSelf seekToSeconds:(weakSelf.currentSeconds - interval) persist:YES];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.skipForwardCommand.enabled = YES;
    cc.skipForwardCommand.preferredIntervals = @[@30];
    id t5 = [cc.skipForwardCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        double interval = 30.0;
        if ([event isKindOfClass:[MPSkipIntervalCommandEvent class]]) {
            interval = ((MPSkipIntervalCommandEvent *)event).interval;
        }
        [weakSelf seekToSeconds:(weakSelf.currentSeconds + interval) persist:YES];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    BOOL hasChapters = (self.document.chapters.count > 0);
    cc.previousTrackCommand.enabled = hasChapters;
    id t6 = [cc.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf previousChapterTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.nextTrackCommand.enabled = hasChapters;
    id t7 = [cc.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf nextChapterTapped];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    [self.remoteCommandTargets removeAllObjects];
    if (t1) [self.remoteCommandTargets addObject:@[cc.playCommand, t1]];
    if (t2) [self.remoteCommandTargets addObject:@[cc.pauseCommand, t2]];
    if (t3) [self.remoteCommandTargets addObject:@[cc.togglePlayPauseCommand, t3]];
    if (t4) [self.remoteCommandTargets addObject:@[cc.skipBackwardCommand, t4]];
    if (t5) [self.remoteCommandTargets addObject:@[cc.skipForwardCommand, t5]];
    if (t6) [self.remoteCommandTargets addObject:@[cc.previousTrackCommand, t6]];
    if (t7) [self.remoteCommandTargets addObject:@[cc.nextTrackCommand, t7]];
    self.remoteCommandsRegistered = YES;
}

- (void)unregisterRemoteCommands {
    if (!self.remoteCommandsRegistered) return;
    for (NSArray *pair in self.remoteCommandTargets) {
        MPRemoteCommand *cmd = pair[0];
        id token = pair[1];
        [cmd removeTarget:token];
    }
    [self.remoteCommandTargets removeAllObjects];
    self.remoteCommandsRegistered = NO;
}

- (void)remoteControlReceivedWithEvent:(UIEvent *)event {
    [self handleRemoteControlEvent:event];
}

- (void)handleRemoteControlEvent:(UIEvent *)event {
    if (event.type != UIEventTypeRemoteControl) return;
    switch (event.subtype) {
        case UIEventSubtypeRemoteControlPlay:
            [self startPlayback];
            break;
        case UIEventSubtypeRemoteControlPause:
        case UIEventSubtypeRemoteControlStop:
            [self pausePlaybackAndSave:YES];
            break;
        case UIEventSubtypeRemoteControlTogglePlayPause:
            [self playPauseTapped];
            break;
        case UIEventSubtypeRemoteControlNextTrack:
            [self nextChapterTapped];
            break;
        case UIEventSubtypeRemoteControlPreviousTrack:
            [self previousChapterTapped];
            break;
        default:
            break;
    }
}

#pragma mark - Chapter Drawer

- (void)toggleChapterDrawer {
    if (self.document.chapters.count == 0) return;
    if (self.drawerVisible) {
        [self hideChapterDrawer];
    } else {
        [self showChapterDrawer];
    }
}

- (void)showChapterDrawer {
    if (self.drawerVisible) return;
    self.drawerVisible = YES;
    self.drawerBackdropView.hidden = NO;
    self.drawerPanelView.hidden = NO;
    [self.chapterTableView reloadData];

    if (self.currentChapterIndex >= 0 && (NSUInteger)self.currentChapterIndex < self.document.chapters.count) {
        NSIndexPath *ip = [NSIndexPath indexPathForRow:self.currentChapterIndex inSection:0];
        [self.chapterTableView scrollToRowAtIndexPath:ip
                                     atScrollPosition:UITableViewScrollPositionMiddle
                                             animated:NO];
    }

    [UIView animateWithDuration:0.24 animations:^{
        self.drawerBackdropView.alpha = 1.0;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    }];
}

- (void)hideChapterDrawer {
    if (!self.drawerVisible) return;
    self.drawerVisible = NO;
    [UIView animateWithDuration:0.22 animations:^{
        self.drawerBackdropView.alpha = 0.0;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    } completion:^(BOOL finished) {
        (void)finished;
        if (!self.drawerVisible) {
            self.drawerBackdropView.hidden = YES;
            self.drawerPanelView.hidden = YES;
        }
    }];
}

#pragma mark - UITableViewDataSource & UITableViewDelegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.document.chapters.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const cellId = @"K93AudioChapterCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellId];
    }

    K93Theme *theme = [K93Theme currentGlobalTheme];
    K93AudioChapter *ch = self.document.chapters[(NSUInteger)indexPath.row];
    BOOL isCurrent = (indexPath.row == self.currentChapterIndex);

    cell.backgroundColor = isCurrent ? theme.libraryChipBackgroundColor : theme.libraryCardColor;
    cell.textLabel.text = [NSString stringWithFormat:@"%ld. %@", (long)(indexPath.row + 1), ch.title ?: @"Chapter"];
    cell.textLabel.font = [UIFont systemFontOfSize:14.0 weight:(isCurrent ? UIFontWeightSemibold : UIFontWeightRegular)];
    cell.textLabel.textColor = isCurrent ? theme.accentColor : theme.textColor;

    NSString *startStr = K93FormatDurationSeconds(ch.startSeconds);
    NSString *durStr = K93FormatDurationSeconds(ch.durationSeconds);
    cell.detailTextLabel.text = [NSString stringWithFormat:@"Start %@ / Length %@", startStr, durStr];
    cell.detailTextLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:11.0] ?: [UIFont systemFontOfSize:11.0];
    cell.detailTextLabel.textColor = theme.secondaryTextColor;
    cell.accessoryType = isCurrent ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.tintColor = theme.accentColor;

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row < self.document.chapters.count) {
        K93AudioChapter *ch = self.document.chapters[(NSUInteger)indexPath.row];
        [self seekToSeconds:ch.startSeconds persist:YES];
        if (!self.isPlaying) {
            [self startPlayback];
        }
        [self hideChapterDrawer];
    }
}

@end
