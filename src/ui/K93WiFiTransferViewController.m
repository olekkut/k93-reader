#import "K93WiFiTransferViewController.h"
#import "K93Theme.h"
#import "K93LibraryManager.h"
#import "K93ModuleRegistry.h"
#import "K93ModalDismissHelper.h"
#import "K93OverlayViewController.h"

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
        case K93BookFormatM4B:
        case K93BookFormatMP3:  return [UIColor colorWithRed:0.13 green:0.29 blue:0.39 alpha:1.0];
        default:                return [UIColor grayColor];
    }
}

static NSString * const kK93KeepAwakePrefKey = @"K93ControlCenterKeepScreenAwake";

static NSString *k93_securityNoteForMode(K93ServerMode mode, BOOL pinEnabled) {
    switch (mode) {
        case K93ServerModeOff:
            return @"Web Server is stopped. Zero open sockets and zero background network overhead.";
        case K93ServerModeReadOnly:
            return @"Read-Only: allows Browser Reader, Local OPDS catalog, downloads, exports, and backups. Rejects all mutations (HTTP 403).";
        case K93ServerModeSimpleUpload:
            return @"Simple Upload: exposes only drag-and-drop book upload and file list with Host and CSRF guard. Blocks all other routes.";
        case K93ServerModeFullControl:
            if (pinEnabled) {
                return @"Full Control with 4-digit PIN: Host allowlist, CSRF guard, 5/60s PIN rate limit, and 128-bit HttpOnly cookie.";
            }
            return @"Full Control: Browser Reader, live notes/ink sync, certificates, and transfers active over Wi-Fi. Enable PIN on shared networks.";
    }
    return @"";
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
        _formatPill.font = [UIFont boldSystemFontOfSize:11.0];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.opaque = YES;
        [self.contentView addSubview:_formatPill];

        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont systemFontOfSize:13.5];
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [self.contentView addSubview:_nameLabel];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);
    self.formatPill.frame = CGRectMake(12.0, floor((h - 20.0) * 0.5), 48.0, 20.0);
    self.nameLabel.frame = CGRectMake(70.0, 0.0, MAX(40.0, w - 82.0), h);
}

@end

@interface K93WiFiTransferViewController () <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>

@property (nonatomic, strong, readwrite, nullable) K93WiFiServer *wifiServer;
@property (nonatomic, copy) NSString *rootDirectory;
@property (nonatomic, strong) NSArray<NSString *> *recentFilenames;
@property (nonatomic, assign) NSInteger copiedButtonTag;
@property (nonatomic, assign) BOOL isScreenVisible;
@property (nonatomic, assign) BOOL didNotifyDismiss;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *statusBadge;
@property (nonatomic, strong) UILabel *statusLabel;

@property (nonatomic, strong) UIView *modeCard;
@property (nonatomic, strong) UILabel *modeHeaderLabel;
@property (nonatomic, strong) UISegmentedControl *modeSegment;
@property (nonatomic, strong) UILabel *modeSecurityLabel;

@property (nonatomic, strong) UIView *urlCard;
@property (nonatomic, strong) UILabel *urlHeaderLabel;
@property (nonatomic, strong) UIView *dashRowBox;
@property (nonatomic, strong) UILabel *dashCaptionLabel;
@property (nonatomic, strong) UILabel *dashValueLabel;
@property (nonatomic, strong) UIButton *dashCopyButton;
@property (nonatomic, strong) UIView *opdsRowBox;
@property (nonatomic, strong) UILabel *opdsCaptionLabel;
@property (nonatomic, strong) UILabel *opdsValueLabel;
@property (nonatomic, strong) UIButton *opdsCopyButton;
@property (nonatomic, strong) UIView *kosyncRowBox;
@property (nonatomic, strong) UILabel *kosyncCaptionLabel;
@property (nonatomic, strong) UILabel *kosyncValueLabel;
@property (nonatomic, strong) UIButton *kosyncCopyButton;
@property (nonatomic, strong) UILabel *urlHintLabel;

@property (nonatomic, strong) UIView *koreaderCard;
@property (nonatomic, strong) UILabel *koreaderTitleLabel;
@property (nonatomic, strong) UILabel *koreaderSubtitleLabel;
@property (nonatomic, strong, readwrite, nullable) UISwitch *localKOReaderSyncSwitch;

@property (nonatomic, strong) UIView *pinCard;
@property (nonatomic, strong) UILabel *pinTitleLabel;
@property (nonatomic, strong) UISwitch *pinSwitch;
@property (nonatomic, strong) UILabel *pinFieldCaption;
@property (nonatomic, strong) UITextField *pinTextField;
@property (nonatomic, strong) UIButton *pinRandomButton;
@property (nonatomic, strong) UILabel *pinHintLabel;

@property (nonatomic, strong) UIView *awakeCard;
@property (nonatomic, strong) UILabel *awakeTitleLabel;
@property (nonatomic, strong) UILabel *awakeSubtitleLabel;
@property (nonatomic, strong) UISwitch *keepAwakeSwitch;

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

@end

@implementation K93WiFiTransferViewController

+ (BOOL)savedKeepScreenAwake {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kK93KeepAwakePrefKey];
}

+ (void)setSavedKeepScreenAwake:(BOOL)keepAwake {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:keepAwake forKey:kK93KeepAwakePrefKey];
    [ud synchronize];
}

+ (UINavigationController *)modalNavigationControllerWithServer:(nullable K93WiFiServer *)server
                                                      themeMode:(K93ThemeMode)themeMode
                                                       delegate:(nullable id<K93WiFiTransferViewControllerDelegate>)delegate {
    K93WiFiTransferViewController *vc = [[K93WiFiTransferViewController alloc] initWithWiFiServer:server
                                                                                        themeMode:themeMode];
    vc.delegate = delegate;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    nav.preferredContentSize = CGSizeMake(560.0, 660.0);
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
        _copiedButtonTag = -1;
        self.title = @"Web Server";
        self.preferredContentSize = CGSizeMake(560.0, 660.0);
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
        _copiedButtonTag = -1;
        self.title = @"Web Server";
        self.preferredContentSize = CGSizeMake(560.0, 660.0);
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if ([NSThread isMainThread]) {
        [UIApplication sharedApplication].idleTimerDisabled = NO;
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [UIApplication sharedApplication].idleTimerDisabled = NO;
        });
    }
}

- (BOOL)isServerRunning {
    return (self.wifiServer != nil && self.wifiServer.isRunning);
}

- (NSString *)dashboardURLDisplayString {
    return self.dashValueLabel.text ?: @"";
}

- (NSString *)localOPDSURLDisplayString {
    return self.opdsValueLabel.text ?: @"";
}

- (NSString *)localKoSyncURLDisplayString {
    return self.kosyncValueLabel.text ?: @"";
}

- (void)setBottomContentInset:(CGFloat)bottomContentInset {
    if (fabs(_bottomContentInset - bottomContentInset) < 0.5) return;
    _bottomContentInset = bottomContentInset;
    if (self.isViewLoaded) {
        [self.view setNeedsLayout];
    }
}

- (void)toggleServerQuick {
    if (self.isServerRunning) {
        [self applyServerMode:K93ServerModeOff persist:YES];
    } else {
        K93ServerMode saved = [K93WiFiServer savedServerMode];
        if (saved == K93ServerModeOff) {
            saved = K93ServerModeFullControl;
        }
        [self applyServerMode:saved persist:YES];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (self.embeddedInShell) {
        self.automaticallyAdjustsScrollViewInsets = NO;
    } else {
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(closeTapped)];
    }

    [self buildSubviews];
    [self registerNotifications];
    [self applyTheme];
    [self syncInitialServerState];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.isScreenVisible = YES;
    self.didNotifyDismiss = NO;
    [self applyTheme];
    [self refreshUIState];
    [self updateIdleTimerState];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.embeddedInShell) {
        [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (!self.embeddedInShell) {
        [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
    }
    self.isScreenVisible = NO;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    self.isScreenVisible = NO;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    if (!self.didNotifyDismiss && (self.isBeingDismissed || self.navigationController.isBeingDismissed)) {
        self.didNotifyDismiss = YES;
        BOOL stillRunning = (self.wifiServer != nil && self.wifiServer.isRunning);
        id<K93WiFiTransferViewControllerDelegate> del = self.delegate;
        if ([del respondsToSelector:@selector(wifiTransferViewControllerDidDismiss:serverStillRunning:)]) {
            [del wifiTransferViewControllerDidDismiss:self serverStillRunning:stillRunning];
        }
    }
}

- (UIView *)createEndpointRowWithCaption:(NSString *)caption
                                     tag:(NSInteger)tag
                              outCaption:(UILabel * __strong *)outCaption
                                outValue:(UILabel * __strong *)outValue
                               outButton:(UIButton * __strong *)outButton {
    UIView *box = [[UIView alloc] initWithFrame:CGRectZero];
    box.layer.cornerRadius = 8.0;
    box.layer.borderWidth = 0.75;

    UILabel *cap = [[UILabel alloc] initWithFrame:CGRectZero];
    cap.text = caption;
    cap.font = [UIFont boldSystemFontOfSize:10.5];
    [box addSubview:cap];

    UILabel *val = [[UILabel alloc] initWithFrame:CGRectZero];
    val.font = [UIFont fontWithName:@"Menlo-Bold" size:14.5] ?: [UIFont boldSystemFontOfSize:14.5];
    val.adjustsFontSizeToFitWidth = YES;
    val.minimumScaleFactor = 0.72;
    [box addSubview:val];

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.tag = tag;
    [btn setTitle:@"Copy" forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:12.5];
    btn.layer.cornerRadius = 7.0;
    [btn addTarget:self action:@selector(copyEndpointTapped:) forControlEvents:UIControlEventTouchUpInside];
    [box addSubview:btn];

    if (outCaption) *outCaption = cap;
    if (outValue) *outValue = val;
    if (outButton) *outButton = btn;
    return box;
}

- (void)buildSubviews {
    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:self.scrollView];

    /* Status badge (crisp bordered label, zero status dots) */
    self.statusBadge = [[UIView alloc] initWithFrame:CGRectZero];
    self.statusBadge.layer.cornerRadius = 8.0;
    self.statusBadge.layer.borderWidth = 1.0;
    [self.scrollView addSubview:self.statusBadge];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLabel.font = [UIFont boldSystemFontOfSize:12.5];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    [self.statusBadge addSubview:self.statusLabel];

    /* Server Mode Card */
    self.modeCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.modeCard.layer.cornerRadius = 10.0;
    self.modeCard.layer.borderWidth = 0.75;
    [self.scrollView addSubview:self.modeCard];

    self.modeHeaderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.modeHeaderLabel.text = @"K93 WEB SERVER MODE";
    self.modeHeaderLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.modeCard addSubview:self.modeHeaderLabel];

    self.modeSegment = [[UISegmentedControl alloc] initWithItems:@[@"Off", @"Read-Only", @"Simple", @"Full"]];
    [self.modeSegment addTarget:self action:@selector(modeSegmentChanged:) forControlEvents:UIControlEventValueChanged];
    [self.modeCard addSubview:self.modeSegment];

    self.modeSecurityLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.modeSecurityLabel.font = [UIFont systemFontOfSize:12.0];
    self.modeSecurityLabel.numberOfLines = 0;
    [self.modeCard addSubview:self.modeSecurityLabel];

    /* Local Network Endpoints Card (Dashboard + Local OPDS + Local kosync) */
    self.urlCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.urlCard.layer.cornerRadius = 10.0;
    self.urlCard.layer.borderWidth = 0.75;
    [self.scrollView addSubview:self.urlCard];

    self.urlHeaderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.urlHeaderLabel.text = @"LOCAL NETWORK URLS";
    self.urlHeaderLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.urlCard addSubview:self.urlHeaderLabel];

    UILabel *dc = nil, *dv = nil, *oc = nil, *ov = nil, *kc = nil, *kv = nil;
    UIButton *db = nil, *ob = nil, *kb = nil;

    self.dashRowBox = [self createEndpointRowWithCaption:@"WEB DASHBOARD & BROWSER READER"
                                                     tag:0
                                              outCaption:&dc
                                                outValue:&dv
                                               outButton:&db];
    self.dashCaptionLabel = dc;
    self.dashValueLabel = dv;
    self.dashCopyButton = db;
    [self.urlCard addSubview:self.dashRowBox];

    self.opdsRowBox = [self createEndpointRowWithCaption:@"LOCAL KOREADER OPDS CATALOG"
                                                     tag:1
                                              outCaption:&oc
                                                outValue:&ov
                                               outButton:&ob];
    self.opdsCaptionLabel = oc;
    self.opdsValueLabel = ov;
    self.opdsCopyButton = ob;
    [self.urlCard addSubview:self.opdsRowBox];

    self.kosyncRowBox = [self createEndpointRowWithCaption:@"LOCAL KOREADER KOSYNC SERVER"
                                                       tag:2
                                                outCaption:&kc
                                                  outValue:&kv
                                                 outButton:&kb];
    self.kosyncCaptionLabel = kc;
    self.kosyncValueLabel = kv;
    self.kosyncCopyButton = kb;
    [self.urlCard addSubview:self.kosyncRowBox];

    self.urlHintLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.urlHintLabel.font = [UIFont systemFontOfSize:11.5];
    self.urlHintLabel.numberOfLines = 2;
    [self.urlCard addSubview:self.urlHintLabel];

    /* Local KOReader Sync Toggle Card */
    self.koreaderCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.koreaderCard.layer.cornerRadius = 10.0;
    self.koreaderCard.layer.borderWidth = 0.75;
    [self.scrollView addSubview:self.koreaderCard];

    self.koreaderTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.koreaderTitleLabel.text = @"Local KOReader Sync (OPDS & kosync)";
    self.koreaderTitleLabel.font = [UIFont boldSystemFontOfSize:13.5];
    [self.koreaderCard addSubview:self.koreaderTitleLabel];

    self.koreaderSubtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.koreaderSubtitleLabel.text = @"Lets Kindle KOReader browse this iPad library via /opds and sync reading progress on LAN.";
    self.koreaderSubtitleLabel.font = [UIFont systemFontOfSize:11.5];
    self.koreaderSubtitleLabel.numberOfLines = 2;
    [self.koreaderCard addSubview:self.koreaderSubtitleLabel];

    self.localKOReaderSyncSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.localKOReaderSyncSwitch addTarget:self action:@selector(localKOReaderSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.koreaderCard addSubview:self.localKOReaderSyncSwitch];

    /* 4-Digit PIN Card */
    self.pinCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.pinCard.layer.cornerRadius = 10.0;
    self.pinCard.layer.borderWidth = 0.75;
    [self.scrollView addSubview:self.pinCard];

    self.pinTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.pinTitleLabel.text = @"Require 4-Digit PIN (Full Control)";
    self.pinTitleLabel.font = [UIFont boldSystemFontOfSize:13.5];
    [self.pinCard addSubview:self.pinTitleLabel];

    self.pinSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.pinSwitch addTarget:self action:@selector(pinSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.pinCard addSubview:self.pinSwitch];

    self.pinFieldCaption = [[UILabel alloc] initWithFrame:CGRectZero];
    self.pinFieldCaption.text = @"PIN CODE";
    self.pinFieldCaption.font = [UIFont boldSystemFontOfSize:11.0];
    [self.pinCard addSubview:self.pinFieldCaption];

    self.pinTextField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.pinTextField.font = [UIFont fontWithName:@"Menlo-Bold" size:18.0] ?: [UIFont boldSystemFontOfSize:18.0];
    self.pinTextField.textAlignment = NSTextAlignmentCenter;
    self.pinTextField.keyboardType = UIKeyboardTypeNumberPad;
    self.pinTextField.placeholder = @"4 digits";
    self.pinTextField.layer.cornerRadius = 7.0;
    self.pinTextField.layer.borderWidth = 0.75;
    self.pinTextField.delegate = self;
    [self.pinTextField addTarget:self action:@selector(pinTextChanged:) forControlEvents:UIControlEventEditingChanged];
    [self.pinCard addSubview:self.pinTextField];

    self.pinRandomButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.pinRandomButton setTitle:@"New PIN" forState:UIControlStateNormal];
    self.pinRandomButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    self.pinRandomButton.layer.cornerRadius = 7.0;
    self.pinRandomButton.layer.borderWidth = 0.75;
    [self.pinRandomButton addTarget:self action:@selector(generatePinTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.pinCard addSubview:self.pinRandomButton];

    self.pinHintLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.pinHintLabel.text = @"128-bit HttpOnly cookie, 5/60s rate limit, and Host/CSRF guard. Zero TLS CPU overhead.";
    self.pinHintLabel.font = [UIFont systemFontOfSize:11.5];
    self.pinHintLabel.numberOfLines = 2;
    [self.pinCard addSubview:self.pinHintLabel];

    /* Keep Screen Awake Card */
    self.awakeCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.awakeCard.layer.cornerRadius = 10.0;
    self.awakeCard.layer.borderWidth = 0.75;
    [self.scrollView addSubview:self.awakeCard];

    self.awakeTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.awakeTitleLabel.text = @"Keep Screen Awake";
    self.awakeTitleLabel.font = [UIFont boldSystemFontOfSize:13.5];
    self.awakeTitleLabel.numberOfLines = 1;
    [self.awakeCard addSubview:self.awakeTitleLabel];

    self.awakeSubtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.awakeSubtitleLabel.text = @"Prevents auto-lock during Wi-Fi transfers or desktop Browser Reader sessions.";
    self.awakeSubtitleLabel.font = [UIFont systemFontOfSize:11.5];
    self.awakeSubtitleLabel.numberOfLines = 2;
    [self.awakeCard addSubview:self.awakeSubtitleLabel];

    self.keepAwakeSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    [self.keepAwakeSwitch addTarget:self action:@selector(keepAwakeSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.awakeCard addSubview:self.keepAwakeSwitch];

    /* Stat cards */
    self.countStatCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.countStatCard.layer.cornerRadius = 10.0;
    self.countStatCard.layer.borderWidth = 0.75;
    [self.scrollView addSubview:self.countStatCard];

    self.countStatValue = [[UILabel alloc] initWithFrame:CGRectZero];
    self.countStatValue.font = [UIFont boldSystemFontOfSize:20.0];
    self.countStatValue.textAlignment = NSTextAlignmentCenter;
    [self.countStatCard addSubview:self.countStatValue];

    self.countStatTitle = [[UILabel alloc] initWithFrame:CGRectZero];
    self.countStatTitle.text = @"Session Uploads";
    self.countStatTitle.font = [UIFont systemFontOfSize:11.5];
    self.countStatTitle.textAlignment = NSTextAlignmentCenter;
    [self.countStatCard addSubview:self.countStatTitle];

    self.bytesStatCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.bytesStatCard.layer.cornerRadius = 10.0;
    self.bytesStatCard.layer.borderWidth = 0.75;
    [self.scrollView addSubview:self.bytesStatCard];

    self.bytesStatValue = [[UILabel alloc] initWithFrame:CGRectZero];
    self.bytesStatValue.font = [UIFont boldSystemFontOfSize:20.0];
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
    self.uploadsCard.layer.cornerRadius = 10.0;
    self.uploadsCard.layer.borderWidth = 0.75;
    self.uploadsCard.clipsToBounds = YES;
    [self.scrollView addSubview:self.uploadsCard];

    self.uploadsHeaderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.uploadsHeaderLabel.text = @"RECENT UPLOADS";
    self.uploadsHeaderLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.uploadsCard addSubview:self.uploadsHeaderLabel];

    self.uploadsTableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.uploadsTableView.backgroundColor = [UIColor clearColor];
    self.uploadsTableView.dataSource = self;
    self.uploadsTableView.delegate = self;
    self.uploadsTableView.rowHeight = 38.0;
    self.uploadsTableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.uploadsTableView registerClass:[K93WiFiUploadRowCell class] forCellReuseIdentifier:@"UploadRow"];
    [self.uploadsCard addSubview:self.uploadsTableView];

    self.uploadsEmptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.uploadsEmptyLabel.text = @"No files uploaded in this session yet.";
    self.uploadsEmptyLabel.font = [UIFont systemFontOfSize:12.5];
    self.uploadsEmptyLabel.textAlignment = NSTextAlignmentCenter;
    self.uploadsEmptyLabel.numberOfLines = 0;
    [self.uploadsCard addSubview:self.uploadsEmptyLabel];
}

- (void)layoutEndpointRow:(UIView *)box
                  caption:(UILabel *)cap
                    value:(UILabel *)val
                   button:(UIButton *)btn
                     inX:(CGFloat)x
                       y:(CGFloat)y
                   width:(CGFloat)width {
    CGFloat rowH = 52.0;
    box.frame = CGRectMake(x, y, width, rowH);
    CGFloat btnW = 72.0;
    CGFloat btnH = 34.0;
    btn.frame = CGRectMake(width - 10.0 - btnW, floor((rowH - btnH) * 0.5), btnW, btnH);
    CGFloat textW = MAX(80.0, width - 28.0 - btnW);
    cap.frame = CGRectMake(10.0, 7.0, textW, 14.0);
    val.frame = CGRectMake(10.0, 23.0, textW, 22.0);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat h = CGRectGetHeight(self.view.bounds);
    self.scrollView.frame = CGRectMake(0.0, 0.0, w, h);
    if (self.embeddedInShell) {
        UIEdgeInsets inset = UIEdgeInsetsMake(84.0, 0.0, 24.0 + self.bottomContentInset, 0.0);
        if (fabs(self.scrollView.contentInset.top - inset.top) > 0.5 ||
            fabs(self.scrollView.contentInset.bottom - inset.bottom) > 0.5) {
            self.scrollView.contentInset = inset;
            self.scrollView.scrollIndicatorInsets = inset;
        }
    }

    CGFloat maxColW = self.embeddedInShell ? 640.0 : (w - 32.0);
    CGFloat contentW = floor(MIN(maxColW, MAX(240.0, w - 32.0)));
    CGFloat pad = floor((w - contentW) * 0.5);
    CGFloat y = 14.0;

    /* Status badge */
    CGSize badgeSz = [self.statusLabel sizeThatFits:CGSizeMake(contentW - 24.0, 28.0)];
    CGFloat badgeW = MIN(contentW, MAX(200.0, badgeSz.width + 28.0));
    self.statusBadge.frame = CGRectMake(floor((w - badgeW) * 0.5), y, badgeW, 30.0);
    self.statusLabel.frame = CGRectInset(self.statusBadge.bounds, 10.0, 0.0);
    y = CGRectGetMaxY(self.statusBadge.frame) + 12.0;

    /* Mode card */
    CGSize noteSz = [self.modeSecurityLabel sizeThatFits:CGSizeMake(contentW - 28.0, 120.0)];
    CGFloat modeCardH = 74.0 + ceil(noteSz.height) + 12.0;
    self.modeCard.frame = CGRectMake(pad, y, contentW, modeCardH);
    self.modeHeaderLabel.frame = CGRectMake(14.0, 10.0, contentW - 28.0, 15.0);
    self.modeSegment.frame = CGRectMake(14.0, 31.0, contentW - 28.0, 32.0);
    self.modeSecurityLabel.frame = CGRectMake(14.0, 71.0, contentW - 28.0, ceil(noteSz.height) + 2.0);
    y = CGRectGetMaxY(self.modeCard.frame) + 12.0;

    /* Local Network URLs card (Dashboard + Local OPDS + Local kosync) */
    CGFloat rowW = contentW - 28.0;
    CGSize hintSz = [self.urlHintLabel sizeThatFits:CGSizeMake(rowW, 60.0)];
    CGFloat urlY = 30.0;
    self.urlHeaderLabel.frame = CGRectMake(14.0, 10.0, rowW, 15.0);
    [self layoutEndpointRow:self.dashRowBox caption:self.dashCaptionLabel value:self.dashValueLabel button:self.dashCopyButton inX:14.0 y:urlY width:rowW];
    urlY += 52.0 + 8.0;
    [self layoutEndpointRow:self.opdsRowBox caption:self.opdsCaptionLabel value:self.opdsValueLabel button:self.opdsCopyButton inX:14.0 y:urlY width:rowW];
    urlY += 52.0 + 8.0;
    [self layoutEndpointRow:self.kosyncRowBox caption:self.kosyncCaptionLabel value:self.kosyncValueLabel button:self.kosyncCopyButton inX:14.0 y:urlY width:rowW];
    urlY += 52.0 + 8.0;
    self.urlHintLabel.frame = CGRectMake(14.0, urlY, rowW, ceil(hintSz.height) + 2.0);
    CGFloat urlCardH = CGRectGetMaxY(self.urlHintLabel.frame) + 10.0;
    self.urlCard.frame = CGRectMake(pad, y, contentW, urlCardH);
    y = CGRectGetMaxY(self.urlCard.frame) + 12.0;

    /* Local KOReader Sync toggle card */
    CGFloat koCardH = 74.0;
    self.koreaderCard.frame = CGRectMake(pad, y, contentW, koCardH);
    CGSize koSwSz = self.localKOReaderSyncSwitch.bounds.size;
    self.localKOReaderSyncSwitch.frame = CGRectMake(contentW - 14.0 - koSwSz.width, floor((koCardH - koSwSz.height) * 0.5), koSwSz.width, koSwSz.height);
    CGFloat koTextW = contentW - 36.0 - koSwSz.width;
    self.koreaderTitleLabel.frame = CGRectMake(14.0, 10.0, koTextW, 22.0);
    self.koreaderSubtitleLabel.frame = CGRectMake(14.0, 34.0, koTextW, 30.0);
    y = CGRectGetMaxY(self.koreaderCard.frame) + 12.0;

    /* PIN card */
    CGFloat pinCardH = 132.0;
    self.pinCard.frame = CGRectMake(pad, y, contentW, pinCardH);
    CGSize swSz = self.pinSwitch.bounds.size;
    self.pinSwitch.frame = CGRectMake(contentW - 14.0 - swSz.width, 10.0, swSz.width, swSz.height);
    self.pinTitleLabel.frame = CGRectMake(14.0, 14.0, contentW - 36.0 - swSz.width, 22.0);
    self.pinFieldCaption.frame = CGRectMake(14.0, 48.0, 76.0, 44.0);
    self.pinTextField.frame = CGRectMake(94.0, 48.0, 126.0, 44.0);
    self.pinRandomButton.frame = CGRectMake(230.0, 48.0, 96.0, 44.0);
    self.pinHintLabel.frame = CGRectMake(14.0, 98.0, contentW - 28.0, 28.0);
    y = CGRectGetMaxY(self.pinCard.frame) + 12.0;

    /* Keep screen awake card */
    CGFloat awakeCardH = 74.0;
    self.awakeCard.frame = CGRectMake(pad, y, contentW, awakeCardH);
    CGSize akSwSz = self.keepAwakeSwitch.bounds.size;
    self.keepAwakeSwitch.frame = CGRectMake(contentW - 14.0 - akSwSz.width, floor((awakeCardH - akSwSz.height) * 0.5), akSwSz.width, akSwSz.height);
    CGFloat awakeTextW = contentW - 36.0 - akSwSz.width;
    self.awakeTitleLabel.frame = CGRectMake(14.0, 10.0, awakeTextW, 22.0);
    self.awakeSubtitleLabel.frame = CGRectMake(14.0, 34.0, awakeTextW, 30.0);
    y = CGRectGetMaxY(self.awakeCard.frame) + 12.0;

    /* Stats row */
    CGFloat gap = 12.0;
    CGFloat statW = floor((contentW - gap) * 0.5);
    CGFloat statH = 58.0;
    self.countStatCard.frame = CGRectMake(pad, y, statW, statH);
    self.countStatValue.frame = CGRectMake(8.0, 7.0, statW - 16.0, 26.0);
    self.countStatTitle.frame = CGRectMake(8.0, 34.0, statW - 16.0, 16.0);

    self.bytesStatCard.frame = CGRectMake(pad + statW + gap, y, contentW - statW - gap, statH);
    CGFloat bw = CGRectGetWidth(self.bytesStatCard.bounds);
    self.bytesStatValue.frame = CGRectMake(8.0, 7.0, bw - 16.0, 26.0);
    self.bytesStatTitle.frame = CGRectMake(8.0, 34.0, bw - 16.0, 16.0);
    y = CGRectGetMaxY(self.countStatCard.frame) + 12.0;

    /* Recent uploads card */
    CGFloat uploadsH = 148.0;
    self.uploadsCard.frame = CGRectMake(pad, y, contentW, uploadsH);
    self.uploadsHeaderLabel.frame = CGRectMake(14.0, 10.0, contentW - 28.0, 15.0);
    CGRect tblFrame = CGRectMake(0.0, 28.0, contentW, uploadsH - 28.0);
    self.uploadsTableView.frame = tblFrame;
    self.uploadsEmptyLabel.frame = CGRectInset(tblFrame, 18.0, 8.0);

    self.scrollView.contentSize = CGSizeMake(w, CGRectGetMaxY(self.uploadsCard.frame) + 20.0);
}

#pragma mark - Theme

- (void)setThemeMode:(K93ThemeMode)themeMode {
    _themeMode = themeMode;
    if (self.isViewLoaded) {
        [self applyTheme];
    }
}

- (void)applyCopyButtonStyle:(UIButton *)btn theme:(K93Theme *)theme {
    if (self.copiedButtonTag == btn.tag) {
        btn.backgroundColor = [UIColor colorWithRed:0.13 green:0.55 blue:0.36 alpha:1.0];
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [btn setTitle:@"Copied" forState:UIControlStateNormal];
    } else {
        btn.backgroundColor = theme.accentColor;
        [btn setTitleColor:theme.onAccentButtonColor forState:UIControlStateNormal];
        [btn setTitle:@"Copy" forState:UIControlStateNormal];
    }
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    self.view.backgroundColor = theme.libraryBackgroundColor;
    self.scrollView.backgroundColor = theme.libraryBackgroundColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = theme.libraryCardColor;
        bar.tintColor = theme.accentColor;
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: theme.textColor};
    }

    NSArray<UIView *> *cards = @[self.statusBadge, self.modeCard, self.urlCard, self.koreaderCard,
                                 self.pinCard, self.awakeCard, self.countStatCard,
                                 self.bytesStatCard, self.uploadsCard];
    for (UIView *c in cards) {
        c.backgroundColor = theme.libraryCardColor;
        c.layer.borderColor = theme.borderColor.CGColor;
    }

    NSArray<UIView *> *rowBoxes = @[self.dashRowBox, self.opdsRowBox, self.kosyncRowBox];
    for (UIView *rb in rowBoxes) {
        rb.backgroundColor = theme.libraryBackgroundColor;
        rb.layer.borderColor = theme.borderColor.CGColor;
    }

    self.modeHeaderLabel.textColor = theme.secondaryTextColor;
    self.modeSegment.tintColor = theme.accentColor;
    UIFont *segNormalFont = [UIFont systemFontOfSize:13.0];
    UIFont *segSelectedFont = [UIFont boldSystemFontOfSize:13.0];
    [self.modeSegment setTitleTextAttributes:@{
        NSForegroundColorAttributeName: theme.accentColor,
        NSFontAttributeName: segNormalFont
    } forState:UIControlStateNormal];
    [self.modeSegment setTitleTextAttributes:@{
        NSForegroundColorAttributeName: theme.onAccentButtonColor,
        NSFontAttributeName: segSelectedFont
    } forState:UIControlStateSelected];
    [self.modeSegment setTitleTextAttributes:@{
        NSForegroundColorAttributeName: theme.onAccentButtonColor,
        NSFontAttributeName: segSelectedFont
    } forState:UIControlStateHighlighted];
    self.modeSecurityLabel.textColor = theme.secondaryTextColor;

    self.urlHeaderLabel.textColor = theme.secondaryTextColor;
    self.dashCaptionLabel.textColor = theme.secondaryTextColor;
    self.dashValueLabel.textColor = theme.accentColor;
    self.opdsCaptionLabel.textColor = theme.secondaryTextColor;
    self.opdsValueLabel.textColor = theme.accentColor;
    self.kosyncCaptionLabel.textColor = theme.secondaryTextColor;
    self.kosyncValueLabel.textColor = theme.accentColor;
    self.urlHintLabel.textColor = theme.secondaryTextColor;

    [self applyCopyButtonStyle:self.dashCopyButton theme:theme];
    [self applyCopyButtonStyle:self.opdsCopyButton theme:theme];
    [self applyCopyButtonStyle:self.kosyncCopyButton theme:theme];

    self.koreaderTitleLabel.textColor = theme.textColor;
    self.koreaderSubtitleLabel.textColor = theme.secondaryTextColor;
    self.localKOReaderSyncSwitch.onTintColor = theme.accentColor;

    self.pinTitleLabel.textColor = theme.textColor;
    self.pinSwitch.onTintColor = theme.accentColor;
    self.pinFieldCaption.textColor = theme.secondaryTextColor;
    self.pinTextField.backgroundColor = theme.libraryBackgroundColor;
    self.pinTextField.textColor = theme.textColor;
    self.pinTextField.layer.borderColor = theme.borderColor.CGColor;
    self.pinTextField.keyboardAppearance = theme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    self.pinRandomButton.backgroundColor = theme.libraryBackgroundColor;
    self.pinRandomButton.layer.borderColor = theme.borderColor.CGColor;
    [self.pinRandomButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
    self.pinHintLabel.textColor = theme.secondaryTextColor;

    self.awakeTitleLabel.textColor = theme.textColor;
    self.awakeSubtitleLabel.textColor = theme.secondaryTextColor;
    self.keepAwakeSwitch.onTintColor = theme.accentColor;

    self.countStatValue.textColor = theme.textColor;
    self.countStatTitle.textColor = theme.secondaryTextColor;
    self.bytesStatValue.textColor = theme.textColor;
    self.bytesStatTitle.textColor = theme.secondaryTextColor;

    self.uploadsHeaderLabel.textColor = theme.secondaryTextColor;
    self.uploadsEmptyLabel.textColor = theme.secondaryTextColor;
    self.uploadsTableView.separatorColor = theme.borderColor;

    [self.uploadsTableView reloadData];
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
    [nc addObserver:self
           selector:@selector(handleModuleNotification:)
               name:K93ModuleRegistryDidChangeNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleDidEnterBackground:)
               name:UIApplicationDidEnterBackgroundNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleWillEnterForeground:)
               name:UIApplicationWillEnterForegroundNotification
             object:nil];
}

- (void)handleDidEnterBackground:(NSNotification *)note {
    (void)note;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
}

- (void)handleWillEnterForeground:(NSNotification *)note {
    (void)note;
    [self updateIdleTimerState];
}

- (void)updateIdleTimerState {
    BOOL shouldKeepAwake = (self.isScreenVisible &&
                            self.keepAwakeSwitch.isOn &&
                            self.wifiServer != nil &&
                            self.wifiServer.isRunning);
    [UIApplication sharedApplication].idleTimerDisabled = shouldKeepAwake;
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

- (void)handleModuleNotification:(NSNotification *)note {
    (void)note;
    [self refreshUIState];
}

- (void)ensureServerInstance {
    if (self.wifiServer) return;
    NSString *dir = self.rootDirectory.length > 0 ? self.rootDirectory : [K93LibraryManager sharedManager].rootDirectory;
    self.wifiServer = [[K93WiFiServer alloc] initWithRootDirectory:dir];
    self.wifiServer.localKOReaderSyncEnabled = [K93WiFiServer savedLocalKOReaderSyncEnabled];
    self.wifiServer.onBooksChanged = ^(NSString * _Nullable affectedPath) {
        if (affectedPath.length > 0) {
            [[K93LibraryManager sharedManager] refreshBookAtPath:affectedPath];
        } else {
            [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:nil];
        }
    };
}

- (void)syncInitialServerState {
    BOOL moduleEnabled = [[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter];
    BOOL pinOn = [K93WiFiServer savedPinEnabled];
    NSString *pinCode = [K93WiFiServer savedPinCode];
    BOOL koSyncOn = [K93WiFiServer savedLocalKOReaderSyncEnabled];

    if (self.wifiServer && self.wifiServer.isRunning) {
        pinOn = self.wifiServer.pinEnabled;
        pinCode = self.wifiServer.pinCode;
        koSyncOn = self.wifiServer.localKOReaderSyncEnabled;
    } else if (moduleEnabled) {
        K93ServerMode savedMode = [K93WiFiServer savedServerMode];
        if (savedMode != K93ServerModeOff) {
            [self applyServerMode:savedMode persist:NO];
        }
    }

    self.pinSwitch.on = pinOn;
    self.pinTextField.text = pinCode;
    self.localKOReaderSyncSwitch.on = koSyncOn;
    self.keepAwakeSwitch.on = [K93WiFiTransferViewController savedKeepScreenAwake];
    [self refreshUIState];
}

- (void)applyServerMode:(K93ServerMode)mode persist:(BOOL)persist {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    if (mode != K93ServerModeOff &&
        ![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter]) {
        [K93ThemedAlertController presentNoticeFrom:self
                                              title:@"Web Server Disabled"
                                            message:@"Enable the Web Server module in Modules & Extensions to start the server."
                                            okTitle:@"OK"
                                              theme:theme
                                         completion:nil];
        [self refreshUIState];
        return;
    }

    [self ensureServerInstance];

    BOOL pinOn = self.pinSwitch.isOn;
    NSString *pin = self.pinTextField.text ?: @"";
    if (pinOn && pin.length == 0) {
        pin = [K93WiFiServer generateRandomPin];
        self.pinTextField.text = pin;
    }
    self.wifiServer.pinEnabled = pinOn;
    self.wifiServer.pinCode = pin;
    self.wifiServer.localKOReaderSyncEnabled = self.localKOReaderSyncSwitch.isOn;

    if (persist) {
        [K93WiFiServer setSavedServerMode:mode];
        [K93WiFiServer setSavedPinEnabled:pinOn];
        [K93WiFiServer setSavedPinCode:pin];
        [K93WiFiServer setSavedLocalKOReaderSyncEnabled:self.localKOReaderSyncSwitch.isOn];
    }

    NSError *err = nil;
    uint16_t port = (self.preferredPort > 0) ? self.preferredPort : 8080;
    if (![self.wifiServer startWithMode:mode port:port loopbackOnly:NO error:&err]) {
        NSError *ephemErr = nil;
        if (mode == K93ServerModeOff || ![self.wifiServer startWithMode:mode port:0 loopbackOnly:NO error:&ephemErr]) {
            [K93ThemedAlertController presentNoticeFrom:self
                                                  title:@"Web Server Error"
                                                message:err.localizedDescription ?: @"Unable to start local HTTP server."
                                                okTitle:@"OK"
                                                  theme:theme
                                             completion:nil];
        }
    }

    [self refreshUIState];
    if ([self.delegate respondsToSelector:@selector(wifiTransferViewController:serverDidChangeState:)]) {
        [self.delegate wifiTransferViewController:self serverDidChangeState:self.wifiServer];
    }
}

- (void)refreshUIState {
    BOOL moduleEnabled = [[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter];
    BOOL running = (moduleEnabled && self.wifiServer && self.wifiServer.isRunning);
    K93ServerMode activeMode = running ? self.wifiServer.serverMode : K93ServerModeOff;
    BOOL koEnabled = self.wifiServer ? self.wifiServer.localKOReaderSyncEnabled : [K93WiFiServer savedLocalKOReaderSyncEnabled];
    if (self.localKOReaderSyncSwitch.isOn != koEnabled) {
        self.localKOReaderSyncSwitch.on = koEnabled;
    }

    self.modeSegment.enabled = moduleEnabled;
    self.modeSegment.selectedSegmentIndex = (NSInteger)activeMode;
    self.localKOReaderSyncSwitch.enabled = moduleEnabled;

    BOOL pinOn = self.pinSwitch.isOn;
    self.pinSwitch.enabled = moduleEnabled;
    self.pinTextField.enabled = moduleEnabled && pinOn;
    self.pinTextField.alpha = (moduleEnabled && pinOn) ? 1.0 : 0.45;
    self.pinRandomButton.enabled = moduleEnabled && pinOn;
    self.pinRandomButton.alpha = (moduleEnabled && pinOn) ? 1.0 : 0.45;

    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    if (!moduleEnabled) {
        self.statusLabel.text = @"MODULE DISABLED";
        self.statusLabel.textColor = [UIColor colorWithRed:0.70 green:0.20 blue:0.16 alpha:1.0];
        self.statusBadge.layer.borderColor = self.statusLabel.textColor.CGColor;
        self.modeSecurityLabel.text = @"Web Server module is turned OFF in Modules & Extensions.";
    } else if (running) {
        UIColor *activeColor = (activeMode == K93ServerModeReadOnly)
            ? [UIColor colorWithRed:0.60 green:0.40 blue:0.08 alpha:1.0]
            : [UIColor colorWithRed:0.12 green:0.46 blue:0.30 alpha:1.0];
        self.statusLabel.text = [NSString stringWithFormat:@"ACTIVE: %@ / PORT %u",
                                 [K93WiFiServer displayNameForMode:activeMode].uppercaseString,
                                 (unsigned)self.wifiServer.boundPort];
        self.statusLabel.textColor = activeColor;
        self.statusBadge.layer.borderColor = activeColor.CGColor;
        self.modeSecurityLabel.text = k93_securityNoteForMode(activeMode, pinOn);
    } else {
        self.statusLabel.text = @"SERVER OFF (0 OPEN PORTS)";
        self.statusLabel.textColor = theme.secondaryTextColor;
        self.statusBadge.layer.borderColor = theme.borderColor.CGColor;
        self.modeSecurityLabel.text = k93_securityNoteForMode(K93ServerModeOff, pinOn);
    }

    if (running) {
        NSString *dashURL = [self.wifiServer serverURLString];
        NSString *opdsURL = [self.wifiServer opdsURLString];
        NSString *koURL = [self.wifiServer kosyncURLString];
        BOOL isSimple = (activeMode == K93ServerModeSimpleUpload);
        BOOL koActive = (koEnabled && !isSimple);
        NSString *koInactiveText = isSimple
            ? @"Disabled in Simple Upload mode"
            : @"Paused (Enable Local KOReader Sync)";

        self.dashValueLabel.text = dashURL;
        self.dashCopyButton.enabled = YES;
        self.dashCopyButton.alpha = 1.0;

        self.opdsValueLabel.text = koActive ? opdsURL : koInactiveText;
        self.opdsCopyButton.enabled = koActive;
        self.opdsCopyButton.alpha = koActive ? 1.0 : 0.45;

        self.kosyncValueLabel.text = koActive ? koURL : koInactiveText;
        self.kosyncCopyButton.enabled = koActive;
        self.kosyncCopyButton.alpha = koActive ? 1.0 : 0.45;

        BOOL hasWiFi = ([K93WiFiServer deviceWiFiIPAddress] != nil);
        self.urlHintLabel.text = hasWiFi
            ? @"Open Web Dashboard on any LAN browser to read books, or add OPDS and kosync URLs in Kindle KOReader."
            : @"No Wi-Fi IP detected. Connect your iPad to Wi-Fi and reopen this tab.";
    } else {
        NSString *ipHint = [K93WiFiServer deviceWiFiIPAddress] ?: @"<ipad-ip>";
        uint16_t port = (self.preferredPort > 0) ? self.preferredPort : 8080;
        self.dashValueLabel.text = [NSString stringWithFormat:@"http://%@:%u (Stopped)", ipHint, (unsigned)port];
        self.opdsValueLabel.text = [NSString stringWithFormat:@"http://%@:%u/opds (Stopped)", ipHint, (unsigned)port];
        self.kosyncValueLabel.text = [NSString stringWithFormat:@"http://%@:%u (Stopped)", ipHint, (unsigned)port];
        self.urlHintLabel.text = @"Select Read-Only, Simple, or Full mode above to start the K93 Web Server.";
        self.dashCopyButton.enabled = NO;
        self.dashCopyButton.alpha = 0.45;
        self.opdsCopyButton.enabled = NO;
        self.opdsCopyButton.alpha = 0.45;
        self.kosyncCopyButton.enabled = NO;
        self.kosyncCopyButton.alpha = 0.45;
    }

    NSUInteger count = self.wifiServer ? self.wifiServer.uploadedFileCount : 0;
    uint64_t bytes = self.wifiServer ? self.wifiServer.totalUploadedBytes : 0;
    self.countStatValue.text = [NSString stringWithFormat:@"%lu", (unsigned long)count];
    self.bytesStatValue.text = k93_wifi_formatBytes(bytes);

    self.recentFilenames = self.wifiServer ? [self.wifiServer recentUploadedFilenames] : @[];
    self.uploadsEmptyLabel.hidden = (self.recentFilenames.count > 0);
    [self.uploadsTableView reloadData];
    [self updateIdleTimerState];
    [self.view setNeedsLayout];
}

#pragma mark - Actions

- (void)localKOReaderSwitchChanged:(UISwitch *)sender {
    BOOL en = sender.isOn;
    [K93WiFiServer setSavedLocalKOReaderSyncEnabled:en];
    if (self.wifiServer) {
        self.wifiServer.localKOReaderSyncEnabled = en;
    }
    [self refreshUIState];
}

- (void)keepAwakeSwitchChanged:(UISwitch *)sender {
    [K93WiFiTransferViewController setSavedKeepScreenAwake:sender.isOn];
    [self updateIdleTimerState];
}

- (void)modeSegmentChanged:(UISegmentedControl *)sender {
    NSInteger idx = sender.selectedSegmentIndex;
    if (idx < K93ServerModeOff || idx > K93ServerModeFullControl) return;
    [self applyServerMode:(K93ServerMode)idx persist:YES];
}

- (void)pinSwitchChanged:(UISwitch *)sender {
    BOOL en = sender.isOn;
    if (en && self.pinTextField.text.length == 0) {
        self.pinTextField.text = [K93WiFiServer generateRandomPin];
    }
    [self persistAndSyncPin];
    [self refreshUIState];
}

- (void)pinTextChanged:(UITextField *)sender {
    NSMutableString *digits = [NSMutableString string];
    NSString *raw = sender.text ?: @"";
    for (NSUInteger i = 0; i < raw.length && digits.length < 4; i++) {
        unichar c = [raw characterAtIndex:i];
        if (c >= '0' && c <= '9') {
            [digits appendFormat:@"%C", c];
        }
    }
    if (![digits isEqualToString:raw]) {
        sender.text = digits;
    }
    [self persistAndSyncPin];
}

- (void)generatePinTapped {
    self.pinTextField.text = [K93WiFiServer generateRandomPin];
    [self persistAndSyncPin];
    [self refreshUIState];
}

- (void)persistAndSyncPin {
    BOOL en = self.pinSwitch.isOn;
    NSString *code = self.pinTextField.text ?: @"";
    [K93WiFiServer setSavedPinEnabled:en];
    [K93WiFiServer setSavedPinCode:code];
    if (self.wifiServer) {
        self.wifiServer.pinEnabled = en;
        self.wifiServer.pinCode = code;
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)copyEndpointTapped:(UIButton *)sender {
    if (!self.wifiServer || !self.wifiServer.isRunning) return;
    NSString *urlStr = nil;
    if (sender.tag == 0) {
        urlStr = [self.wifiServer serverURLString];
    } else if (sender.tag == 1) {
        urlStr = [self.wifiServer opdsURLString];
    } else if (sender.tag == 2) {
        urlStr = [self.wifiServer kosyncURLString];
    }
    if (urlStr.length == 0) return;

    [UIPasteboard generalPasteboard].string = urlStr;
    self.copiedButtonTag = sender.tag;
    [self applyTheme];

    NSInteger tagSnapshot = sender.tag;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.copiedButtonTag == tagSnapshot) {
            strongSelf.copiedButtonTag = -1;
            [strongSelf applyTheme];
        }
    });
}

- (void)closeTapped {
    [self.view endEditing:YES];
    self.isScreenVisible = NO;
    self.didNotifyDismiss = YES;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    BOOL stillRunning = (self.wifiServer != nil && self.wifiServer.isRunning);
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
