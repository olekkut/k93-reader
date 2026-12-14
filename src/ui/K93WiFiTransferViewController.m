#import "K93WiFiTransferViewController.h"
#import "K93Theme.h"
#import "K93LibraryManager.h"

static NSString *k93_wifi_formatBytes(uint64_t bytes) {
    if (bytes < 1024ULL) {
        return [NSString stringWithFormat:@"%llu B", (unsigned long long)bytes];
    }
    if (bytes < 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    }
    return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
}

static UIColor *k93_wifi_badgeColorForFormat(K93BookFormat format) {
    switch (format) {
        case K93BookFormatEPUB: return [UIColor colorWithRed:0.18 green:0.46 blue:0.78 alpha:1.0];
        case K93BookFormatPDF:  return [UIColor colorWithRed:0.76 green:0.22 blue:0.20 alpha:1.0];
        case K93BookFormatDjVu: return [UIColor colorWithRed:0.09 green:0.52 blue:0.56 alpha:1.0];
        case K93BookFormatFB2:  return [UIColor colorWithRed:0.82 green:0.46 blue:0.12 alpha:1.0];
        case K93BookFormatMOBI: return [UIColor colorWithRed:0.26 green:0.30 blue:0.70 alpha:1.0];
        case K93BookFormatRTF:  return [UIColor colorWithRed:0.58 green:0.34 blue:0.20 alpha:1.0];
        case K93BookFormatHTML: return [UIColor colorWithRed:0.84 green:0.32 blue:0.26 alpha:1.0];
        case K93BookFormatDOCX: return [UIColor colorWithRed:0.14 green:0.34 blue:0.64 alpha:1.0];
        case K93BookFormatCBZ:  return [UIColor colorWithRed:0.56 green:0.28 blue:0.72 alpha:1.0];
        case K93BookFormatMD:   return [UIColor colorWithRed:0.18 green:0.56 blue:0.40 alpha:1.0];
        case K93BookFormatTXT:  return [UIColor colorWithRed:0.45 green:0.47 blue:0.50 alpha:1.0];
        default:                return [UIColor grayColor];
    }
}

@interface K93WiFiUploadRowCell : UITableViewCell
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UILabel *nameLabel;
@end

@implementation K93WiFiUploadRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont boldSystemFontOfSize:10.0];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.layer.cornerRadius = 4.0;
        _formatPill.clipsToBounds = YES;
        [self.contentView addSubview:_formatPill];

        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont systemFontOfSize:14.0];
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [self.contentView addSubview:_nameLabel];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);
    self.formatPill.frame = CGRectMake(12.0, floor((h - 20.0) * 0.5), 46.0, 20.0);
    self.nameLabel.frame = CGRectMake(68.0, 0.0, MAX(40.0, w - 80.0), h);
}

@end

@interface K93WiFiTransferViewController () <UITableViewDataSource, UITableViewDelegate>

@property (nonatomic, strong, readwrite, nullable) K93WiFiServer *wifiServer;
@property (nonatomic, copy) NSString *rootDirectory;
@property (nonatomic, assign) BOOL ownsServerCallback;
@property (nonatomic, strong) NSArray<NSString *> *recentFilenames;
@property (nonatomic, assign) BOOL copiedFeedbackActive;

@property (nonatomic, strong) UIView *statusPill;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *statusLabel;

@property (nonatomic, strong) UIView *urlCard;
@property (nonatomic, strong) UILabel *urlCaptionLabel;
@property (nonatomic, strong) UILabel *urlValueLabel;
@property (nonatomic, strong) UILabel *urlHintLabel;
@property (nonatomic, strong) UIButton *urlCopyButton;

@property (nonatomic, strong) UIView *countStatCard;
@property (nonatomic, strong) UILabel *countStatValue;
@property (nonatomic, strong) UILabel *countStatTitle;

@property (nonatomic, strong) UIView *bytesStatCard;
@property (nonatomic, strong) UILabel *bytesStatValue;
@property (nonatomic, strong) UILabel *bytesStatTitle;

@property (nonatomic, strong) UIView *uploadsCard;
@property (nonatomic, strong) UILabel *uploadsHeaderLabel;
@property (nonatomic, strong) UITableView *uploadsTableView;
@property (nonatomic, strong) UILabel *uploadsEmptyLabel;

@property (nonatomic, strong) UIButton *toggleServerButton;
@property (nonatomic, strong) UIButton *closeButton;

@end

@implementation K93WiFiTransferViewController

+ (UINavigationController *)modalNavigationControllerWithServer:(nullable K93WiFiServer *)server
                                                      themeMode:(K93ThemeMode)themeMode
                                                       delegate:(nullable id<K93WiFiTransferViewControllerDelegate>)delegate {
    K93WiFiTransferViewController *vc = [[K93WiFiTransferViewController alloc] initWithWiFiServer:server
                                                                                        themeMode:themeMode];
    vc.delegate = delegate;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    nav.preferredContentSize = CGSizeMake(520.0, 560.0);
    return nav;
}

- (instancetype)initWithWiFiServer:(nullable K93WiFiServer *)server
                         themeMode:(K93ThemeMode)themeMode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _wifiServer = server;
        _rootDirectory = server.rootDirectory ?: [K93LibraryManager sharedManager].rootDirectory;
        _preferredPort = (server && server.boundPort > 0) ? server.boundPort : 8080;
        _themeMode = themeMode;
        _recentFilenames = server ? [server recentUploadedFilenames] : @[];
        self.title = @"Wi-Fi Transfer";
        self.preferredContentSize = CGSizeMake(520.0, 560.0);
    }
    return self;
}

- (instancetype)initWithRootDirectory:(NSString *)rootDirectory
                            themeMode:(K93ThemeMode)themeMode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _rootDirectory = [rootDirectory copy];
        _preferredPort = 8080;
        _themeMode = themeMode;
        _recentFilenames = @[];
        self.title = @"Wi-Fi Transfer";
        self.preferredContentSize = CGSizeMake(520.0, 560.0);
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(closeTapped)];

    [self buildSubviews];
    [self registerNotifications];
    [self applyTheme];

    if (!self.wifiServer || !self.wifiServer.isRunning) {
        [self startServerIfNeeded];
    } else {
        [self refreshUIState];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTheme];
    [self refreshUIState];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.statusDot.layer removeAllAnimations];
}

- (void)buildSubviews {
    /* Status pill */
    self.statusPill = [[UIView alloc] initWithFrame:CGRectZero];
    self.statusPill.layer.cornerRadius = 15.0;
    self.statusPill.layer.borderWidth = 0.75;
    [self.view addSubview:self.statusPill];

    self.statusDot = [[UIView alloc] initWithFrame:CGRectZero];
    self.statusDot.layer.cornerRadius = 5.0;
    [self.statusPill addSubview:self.statusDot];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLabel.font = [UIFont boldSystemFontOfSize:13.0];
    [self.statusPill addSubview:self.statusLabel];

    /* URL Card */
    self.urlCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.urlCard.layer.cornerRadius = 12.0;
    self.urlCard.layer.borderWidth = 0.75;
    [self.view addSubview:self.urlCard];

    self.urlCaptionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.urlCaptionLabel.text = @"OPEN IN ANY BROWSER ON YOUR WI-FI NETWORK";
    self.urlCaptionLabel.font = [UIFont boldSystemFontOfSize:10.5];
    self.urlCaptionLabel.textAlignment = NSTextAlignmentCenter;
    [self.urlCard addSubview:self.urlCaptionLabel];

    self.urlValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.urlValueLabel.font = [UIFont fontWithName:@"Menlo-Bold" size:21.0] ?: [UIFont boldSystemFontOfSize:21.0];
    self.urlValueLabel.textAlignment = NSTextAlignmentCenter;
    self.urlValueLabel.adjustsFontSizeToFitWidth = YES;
    self.urlValueLabel.minimumScaleFactor = 0.65;
    [self.urlCard addSubview:self.urlValueLabel];

    self.urlHintLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.urlHintLabel.font = [UIFont systemFontOfSize:12.0];
    self.urlHintLabel.textAlignment = NSTextAlignmentCenter;
    self.urlHintLabel.numberOfLines = 2;
    [self.urlCard addSubview:self.urlHintLabel];

    self.urlCopyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.urlCopyButton setTitle:@"Copy URL" forState:UIControlStateNormal];
    self.urlCopyButton.titleLabel.font = [UIFont boldSystemFontOfSize:14.0];
    self.urlCopyButton.layer.cornerRadius = 8.0;
    [self.urlCopyButton addTarget:self action:@selector(copyURLTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.urlCard addSubview:self.urlCopyButton];

    /* Stat cards */
    self.countStatCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.countStatCard.layer.cornerRadius = 10.0;
    self.countStatCard.layer.borderWidth = 0.75;
    [self.view addSubview:self.countStatCard];

    self.countStatValue = [[UILabel alloc] initWithFrame:CGRectZero];
    self.countStatValue.font = [UIFont boldSystemFontOfSize:22.0];
    self.countStatValue.textAlignment = NSTextAlignmentCenter;
    [self.countStatCard addSubview:self.countStatValue];

    self.countStatTitle = [[UILabel alloc] initWithFrame:CGRectZero];
    self.countStatTitle.text = @"Uploaded Books";
    self.countStatTitle.font = [UIFont systemFontOfSize:11.5];
    self.countStatTitle.textAlignment = NSTextAlignmentCenter;
    [self.countStatCard addSubview:self.countStatTitle];

    self.bytesStatCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.bytesStatCard.layer.cornerRadius = 10.0;
    self.bytesStatCard.layer.borderWidth = 0.75;
    [self.view addSubview:self.bytesStatCard];

    self.bytesStatValue = [[UILabel alloc] initWithFrame:CGRectZero];
    self.bytesStatValue.font = [UIFont boldSystemFontOfSize:22.0];
    self.bytesStatValue.textAlignment = NSTextAlignmentCenter;
    self.bytesStatValue.adjustsFontSizeToFitWidth = YES;
    self.bytesStatValue.minimumScaleFactor = 0.7;
    [self.bytesStatCard addSubview:self.bytesStatValue];

    self.bytesStatTitle = [[UILabel alloc] initWithFrame:CGRectZero];
    self.bytesStatTitle.text = @"Transferred";
    self.bytesStatTitle.font = [UIFont systemFontOfSize:11.5];
    self.bytesStatTitle.textAlignment = NSTextAlignmentCenter;
    [self.bytesStatCard addSubview:self.bytesStatTitle];

    /* Recent uploads card */
    self.uploadsCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.uploadsCard.layer.cornerRadius = 12.0;
    self.uploadsCard.layer.borderWidth = 0.75;
    self.uploadsCard.clipsToBounds = YES;
    [self.view addSubview:self.uploadsCard];

    self.uploadsHeaderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.uploadsHeaderLabel.text = @"RECENT UPLOADS";
    self.uploadsHeaderLabel.font = [UIFont boldSystemFontOfSize:10.5];
    [self.uploadsCard addSubview:self.uploadsHeaderLabel];

    self.uploadsTableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.uploadsTableView.backgroundColor = [UIColor clearColor];
    self.uploadsTableView.dataSource = self;
    self.uploadsTableView.delegate = self;
    self.uploadsTableView.rowHeight = 40.0;
    self.uploadsTableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.uploadsTableView registerClass:[K93WiFiUploadRowCell class] forCellReuseIdentifier:@"UploadRow"];
    [self.uploadsCard addSubview:self.uploadsTableView];

    self.uploadsEmptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.uploadsEmptyLabel.text = @"Waiting for incoming books…\nDrop files in your browser to see them appear live here.";
    self.uploadsEmptyLabel.font = [UIFont systemFontOfSize:13.0];
    self.uploadsEmptyLabel.textAlignment = NSTextAlignmentCenter;
    self.uploadsEmptyLabel.numberOfLines = 0;
    [self.uploadsCard addSubview:self.uploadsEmptyLabel];

    /* Bottom controls */
    self.toggleServerButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.toggleServerButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    self.toggleServerButton.layer.cornerRadius = 10.0;
    self.toggleServerButton.layer.borderWidth = 1.0;
    [self.toggleServerButton addTarget:self action:@selector(toggleServerTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.toggleServerButton];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.closeButton setTitle:@"Close" forState:UIControlStateNormal];
    self.closeButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    self.closeButton.layer.cornerRadius = 10.0;
    self.closeButton.layer.borderWidth = 0.75;
    [self.closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.closeButton];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat h = CGRectGetHeight(self.view.bounds);
    CGFloat topY = self.topLayoutGuide.length + 14.0;
    CGFloat pad = 18.0;
    CGFloat contentW = MAX(240.0, w - pad * 2.0);

    /* Status pill */
    CGSize pillTextSz = [self.statusLabel sizeThatFits:CGSizeMake(contentW - 40.0, 30.0)];
    CGFloat pillW = MIN(contentW, pillTextSz.width + 42.0);
    self.statusPill.frame = CGRectMake(floor((w - pillW) * 0.5), topY, pillW, 30.0);
    self.statusDot.frame = CGRectMake(12.0, 10.0, 10.0, 10.0);
    self.statusLabel.frame = CGRectMake(28.0, 0.0, pillW - 40.0, 30.0);

    CGFloat y = CGRectGetMaxY(self.statusPill.frame) + 14.0;

    /* URL Card */
    CGFloat urlCardH = 148.0;
    self.urlCard.frame = CGRectMake(pad, y, contentW, urlCardH);
    self.urlCaptionLabel.frame = CGRectMake(14.0, 12.0, contentW - 28.0, 16.0);
    self.urlValueLabel.frame = CGRectMake(14.0, 32.0, contentW - 28.0, 32.0);
    self.urlHintLabel.frame = CGRectMake(16.0, 66.0, contentW - 32.0, 32.0);
    CGFloat copyW = MIN(170.0, contentW - 40.0);
    self.urlCopyButton.frame = CGRectMake(floor((contentW - copyW) * 0.5), 104.0, copyW, 32.0);

    y = CGRectGetMaxY(self.urlCard.frame) + 12.0;

    /* Stats Row */
    CGFloat gap = 12.0;
    CGFloat statW = floor((contentW - gap) * 0.5);
    CGFloat statH = 62.0;
    self.countStatCard.frame = CGRectMake(pad, y, statW, statH);
    self.countStatValue.frame = CGRectMake(8.0, 8.0, statW - 16.0, 28.0);
    self.countStatTitle.frame = CGRectMake(8.0, 37.0, statW - 16.0, 16.0);

    self.bytesStatCard.frame = CGRectMake(pad + statW + gap, y, contentW - statW - gap, statH);
    CGFloat bw = CGRectGetWidth(self.bytesStatCard.bounds);
    self.bytesStatValue.frame = CGRectMake(8.0, 8.0, bw - 16.0, 28.0);
    self.bytesStatTitle.frame = CGRectMake(8.0, 37.0, bw - 16.0, 16.0);

    y = CGRectGetMaxY(self.countStatCard.frame) + 12.0;

    /* Footer buttons */
    CGFloat btnH = 44.0;
    CGFloat footerY = h - btnH - 16.0;
    CGFloat btnW = floor((contentW - gap) * 0.5);
    self.toggleServerButton.frame = CGRectMake(pad, footerY, btnW, btnH);
    self.closeButton.frame = CGRectMake(pad + btnW + gap, footerY, contentW - btnW - gap, btnH);

    /* Recent uploads card */
    CGFloat uploadsH = MAX(92.0, footerY - y - 14.0);
    self.uploadsCard.frame = CGRectMake(pad, y, contentW, uploadsH);
    self.uploadsHeaderLabel.frame = CGRectMake(14.0, 10.0, contentW - 28.0, 16.0);
    CGRect tableFrame = CGRectMake(0.0, 30.0, contentW, MAX(40.0, uploadsH - 30.0));
    self.uploadsTableView.frame = tableFrame;
    self.uploadsEmptyLabel.frame = CGRectInset(tableFrame, 20.0, 8.0);
}

#pragma mark - Theme

- (void)setThemeMode:(K93ThemeMode)themeMode {
    _themeMode = themeMode;
    if (self.isViewLoaded) {
        [self applyTheme];
    }
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    self.view.backgroundColor = theme.libraryBackgroundColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = theme.libraryCardColor;
        bar.tintColor = theme.accentColor;
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: theme.textColor};
    }

    NSArray<UIView *> *cards = @[self.statusPill, self.urlCard, self.countStatCard, self.bytesStatCard, self.uploadsCard];
    for (UIView *c in cards) {
        c.backgroundColor = theme.libraryCardColor;
        c.layer.borderColor = theme.borderColor.CGColor;
    }

    self.statusLabel.textColor = theme.textColor;
    self.urlCaptionLabel.textColor = theme.secondaryTextColor;
    self.urlValueLabel.textColor = theme.accentColor;
    self.urlHintLabel.textColor = theme.secondaryTextColor;

    if (!self.copiedFeedbackActive) {
        self.urlCopyButton.backgroundColor = theme.accentColor;
        [self.urlCopyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    }

    self.countStatValue.textColor = theme.textColor;
    self.countStatTitle.textColor = theme.secondaryTextColor;
    self.bytesStatValue.textColor = theme.textColor;
    self.bytesStatTitle.textColor = theme.secondaryTextColor;

    self.uploadsHeaderLabel.textColor = theme.secondaryTextColor;
    self.uploadsEmptyLabel.textColor = theme.secondaryTextColor;
    self.uploadsTableView.separatorColor = theme.borderColor;

    self.closeButton.backgroundColor = theme.libraryCardColor;
    self.closeButton.layer.borderColor = theme.borderColor.CGColor;
    [self.closeButton setTitleColor:theme.textColor forState:UIControlStateNormal];

    [self updateToggleButtonStyling];
    [self.uploadsTableView reloadData];
}

- (void)updateToggleButtonStyling {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    BOOL running = self.wifiServer.isRunning;
    if (running) {
        UIColor *danger = [UIColor colorWithRed:0.82 green:0.24 blue:0.21 alpha:1.0];
        [self.toggleServerButton setTitle:@"Stop Server" forState:UIControlStateNormal];
        [self.toggleServerButton setTitleColor:danger forState:UIControlStateNormal];
        self.toggleServerButton.backgroundColor = [danger colorWithAlphaComponent:theme.isDark ? 0.16 : 0.08];
        self.toggleServerButton.layer.borderColor = danger.CGColor;
    } else {
        [self.toggleServerButton setTitle:@"Start Server" forState:UIControlStateNormal];
        [self.toggleServerButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        self.toggleServerButton.backgroundColor = theme.accentColor;
        self.toggleServerButton.layer.borderColor = theme.accentColor.CGColor;
    }
}

#pragma mark - Server Lifecycle & Notifications

- (void)registerNotifications {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(handleUploadNotification:)
               name:K93WiFiServerDidUploadFileNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleDeleteNotification:)
               name:K93WiFiServerDidDeleteFileNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleStateNotification:)
               name:K93WiFiServerStateDidChangeNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleThemeNotification:)
               name:K93ThemeDidChangeNotification
             object:nil];
}

- (void)handleUploadNotification:(NSNotification *)note {
    if (note.object != self.wifiServer) return;
    NSString *path = note.userInfo[K93WiFiServerFilePathKey];
    [self refreshUIState];
    if ([self.delegate respondsToSelector:@selector(wifiTransferViewController:didReceiveBookAtPath:)]) {
        [self.delegate wifiTransferViewController:self didReceiveBookAtPath:path];
    }
}

- (void)handleDeleteNotification:(NSNotification *)note {
    if (note.object != self.wifiServer) return;
    [self refreshUIState];
    if ([self.delegate respondsToSelector:@selector(wifiTransferViewController:didReceiveBookAtPath:)]) {
        [self.delegate wifiTransferViewController:self didReceiveBookAtPath:nil];
    }
}

- (void)handleStateNotification:(NSNotification *)note {
    if (note.object != self.wifiServer) return;
    [self refreshUIState];
    if ([self.delegate respondsToSelector:@selector(wifiTransferViewController:serverDidChangeState:)]) {
        [self.delegate wifiTransferViewController:self serverDidChangeState:self.wifiServer];
    }
}

- (void)handleThemeNotification:(NSNotification *)note {
    (void)note;
    self.themeMode = [K93Theme savedGlobalThemeMode];
}

- (void)startServerIfNeeded {
    if (!self.wifiServer) {
        NSString *dir = self.rootDirectory.length > 0 ? self.rootDirectory : [K93LibraryManager sharedManager].rootDirectory;
        self.wifiServer = [[K93WiFiServer alloc] initWithRootDirectory:dir];
        self.ownsServerCallback = YES;
        self.wifiServer.onBooksChanged = ^(NSString * _Nullable affectedPath) {
            if (affectedPath.length > 0) {
                [[K93LibraryManager sharedManager] refreshBookAtPath:affectedPath];
            } else {
                [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:nil];
            }
        };
    }

    if (!self.wifiServer.isRunning) {
        NSError *err = nil;
        uint16_t port = (self.preferredPort > 0) ? self.preferredPort : 8080;
        if (![self.wifiServer startOnPort:port error:&err]) {
            /* Fallback to ephemeral port if 8080 is busy */
            NSError *ephemErr = nil;
            if (![self.wifiServer startOnPort:0 error:&ephemErr]) {
                UIAlertController *fail =
                    [UIAlertController alertControllerWithTitle:@"Wi-Fi Server Error"
                                                        message:err.localizedDescription ?: @"Unable to start local HTTP server."
                                                 preferredStyle:UIAlertControllerStyleAlert];
                [fail addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [self presentViewController:fail animated:YES completion:nil];
            }
        }
    }

    [self refreshUIState];
}

- (void)refreshUIState {
    BOOL running = self.wifiServer.isRunning;
    [self.statusDot.layer removeAllAnimations];

    if (running) {
        UIColor *green = [UIColor colorWithRed:0.13 green:0.63 blue:0.42 alpha:1.0];
        self.statusDot.backgroundColor = green;
        self.statusLabel.text = [NSString stringWithFormat:@"Server Active · Port %u", (unsigned)self.wifiServer.boundPort];

        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @(1.0);
        pulse.toValue = @(0.32);
        pulse.duration = 0.95;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        [self.statusDot.layer addAnimation:pulse forKey:@"k93Pulse"];

        NSString *urlStr = [self.wifiServer serverURLString];
        self.urlValueLabel.text = urlStr;
        BOOL hasWiFi = ([K93WiFiServer deviceWiFiIPAddress] != nil);
        self.urlHintLabel.text = hasWiFi
            ? @"Keep this screen or K93Reader open while transferring books."
            : @"No active Wi-Fi IP detected. Connect your iPad to Wi-Fi and reopen.";
        self.urlCopyButton.enabled = YES;
        self.urlCopyButton.alpha = 1.0;
    } else {
        self.statusDot.backgroundColor = [UIColor colorWithWhite:0.55 alpha:1.0];
        self.statusLabel.text = @"Server Stopped";
        self.urlValueLabel.text = @"http://—";
        self.urlHintLabel.text = @"Tap Start Server below to resume local Wi-Fi book transfers.";
        self.urlCopyButton.enabled = NO;
        self.urlCopyButton.alpha = 0.45;
    }

    NSUInteger count = self.wifiServer ? self.wifiServer.uploadedFileCount : 0;
    uint64_t bytes = self.wifiServer ? self.wifiServer.totalUploadedBytes : 0;
    self.countStatValue.text = [NSString stringWithFormat:@"%lu", (unsigned long)count];
    self.bytesStatValue.text = k93_wifi_formatBytes(bytes);

    self.recentFilenames = self.wifiServer ? [self.wifiServer recentUploadedFilenames] : @[];
    self.uploadsEmptyLabel.hidden = (self.recentFilenames.count > 0);
    [self.uploadsTableView reloadData];

    [self updateToggleButtonStyling];
    [self.view setNeedsLayout];
}

#pragma mark - Actions

- (void)copyURLTapped {
    if (!self.wifiServer || !self.wifiServer.isRunning) return;
    NSString *urlStr = [self.wifiServer serverURLString];
    if (urlStr.length == 0) return;

    [UIPasteboard generalPasteboard].string = urlStr;
    self.copiedFeedbackActive = YES;
    [self.urlCopyButton setTitle:@"Copied to Clipboard" forState:UIControlStateNormal];
    self.urlCopyButton.backgroundColor = [UIColor colorWithRed:0.13 green:0.60 blue:0.40 alpha:1.0];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.copiedFeedbackActive = NO;
        [strongSelf.urlCopyButton setTitle:@"Copy URL" forState:UIControlStateNormal];
        [strongSelf applyTheme];
    });
}

- (void)toggleServerTapped {
    if (self.wifiServer.isRunning) {
        [self.wifiServer stop];
        [self refreshUIState];
    } else {
        [self startServerIfNeeded];
    }
}

- (void)closeTapped {
    BOOL stillRunning = self.wifiServer.isRunning;
    id<K93WiFiTransferViewControllerDelegate> del = self.delegate;
    __weak typeof(self) weakSelf = self;
    [self dismissViewControllerAnimated:YES completion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf && [del respondsToSelector:@selector(wifiTransferViewControllerDidDismiss:serverStillRunning:)]) {
            [del wifiTransferViewControllerDidDismiss:strongSelf serverStillRunning:stillRunning];
        }
    }];
}

#pragma mark - UITableViewDataSource

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.recentFilenames.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93WiFiUploadRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"UploadRow" forIndexPath:indexPath];
    NSString *fname = self.recentFilenames[(NSUInteger)indexPath.row];
    K93BookFormat fmt = K93BookFormatFromPath(fname);
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];

    cell.formatPill.text = K93BookFormatBadgeTitle(fmt);
    cell.formatPill.backgroundColor = k93_wifi_badgeColorForFormat(fmt);
    cell.nameLabel.text = fname;
    cell.nameLabel.textColor = theme.textColor;
    return cell;
}

@end
