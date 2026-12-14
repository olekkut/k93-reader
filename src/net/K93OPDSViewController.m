#import "K93OPDSViewController.h"
#import "K93OPDSClient.h"
#import "../engines/K93LibraryManager.h"
#import "../ui/K93Theme.h"

static UIColor *k93_opds_badgeColorForExt(NSString *ext) {
    NSString *u = ext.uppercaseString ?: @"";
    if ([u isEqualToString:@"EPUB"]) return [UIColor colorWithRed:0.18 green:0.46 blue:0.78 alpha:1.0];
    if ([u isEqualToString:@"PDF"])  return [UIColor colorWithRed:0.76 green:0.22 blue:0.20 alpha:1.0];
    if ([u isEqualToString:@"DJVU"] || [u isEqualToString:@"DJV"]) return [UIColor colorWithRed:0.09 green:0.52 blue:0.56 alpha:1.0];
    if ([u isEqualToString:@"FB2"] || [u isEqualToString:@"FB2.ZIP"]) return [UIColor colorWithRed:0.82 green:0.46 blue:0.12 alpha:1.0];
    if ([u isEqualToString:@"MOBI"] || [u isEqualToString:@"PRC"] || [u isEqualToString:@"AZW"]) return [UIColor colorWithRed:0.26 green:0.30 blue:0.70 alpha:1.0];
    if ([u isEqualToString:@"RTF"])  return [UIColor colorWithRed:0.58 green:0.34 blue:0.20 alpha:1.0];
    if ([u isEqualToString:@"CBZ"])  return [UIColor colorWithRed:0.56 green:0.28 blue:0.72 alpha:1.0];
    if ([u isEqualToString:@"DOCX"]) return [UIColor colorWithRed:0.14 green:0.34 blue:0.64 alpha:1.0];
    if ([u isEqualToString:@"HTML"] || [u isEqualToString:@"HTM"]) return [UIColor colorWithRed:0.84 green:0.32 blue:0.26 alpha:1.0];
    if ([u isEqualToString:@"MD"])   return [UIColor colorWithRed:0.18 green:0.56 blue:0.40 alpha:1.0];
    if ([u isEqualToString:@"M4B"] || [u isEqualToString:@"MP3"]) return [UIColor colorWithRed:0.16 green:0.50 blue:0.44 alpha:1.0];
    return [UIColor colorWithRed:0.45 green:0.47 blue:0.50 alpha:1.0];
}

static NSString *k93_opds_formatBytes(int64_t bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
}

@interface K93OPDSRowCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, assign) BOOL showsFormatPill;
@end

@implementation K93OPDSRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont boldSystemFontOfSize:15.5];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont systemFontOfSize:12.5];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_subtitleLabel];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont boldSystemFontOfSize:10.0];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.layer.cornerRadius = 5.0;
        _formatPill.clipsToBounds = YES;
        [self.contentView addSubview:_formatPill];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);
    CGFloat leftPad = 16.0;
    CGFloat rightEdge = w - 14.0;

    if (self.showsFormatPill) {
        self.formatPill.hidden = NO;
        CGFloat pillW = 54.0;
        self.formatPill.frame = CGRectMake(rightEdge - pillW, floor((h - 22.0) * 0.5), pillW, 22.0);
        rightEdge -= (pillW + 10.0);
    } else {
        self.formatPill.hidden = YES;
    }

    CGFloat textW = MAX(80.0, rightEdge - leftPad);
    self.titleLabel.frame = CGRectMake(leftPad, 12.0, textW, 21.0);
    self.subtitleLabel.frame = CGRectMake(leftPad, 36.0, textW, 17.0);
}

@end

@interface K93OPDSViewController ()
@property (nonatomic, assign) BOOL isRootCatalogList;
@property (nonatomic, copy, nullable) NSString *feedURLString;
@property (nonatomic, copy, nullable) NSString *authUsername;
@property (nonatomic, copy, nullable) NSString *authPassword;
@property (nonatomic, strong) NSArray<K93OPDSCatalog *> *catalogs;
@property (nonatomic, strong, nullable) K93OPDSFeed *feed;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic, assign) BOOL lastErrorWasAuthRequired;
@property (nonatomic, assign) BOOL isLoading;

@property (nonatomic, strong) UIView *stateContainer;
@property (nonatomic, strong) UILabel *stateTitleLabel;
@property (nonatomic, strong) UILabel *stateDetailLabel;
@property (nonatomic, strong) UIButton *stateActionButton;

@property (nonatomic, strong) UIView *downloadBanner;
@property (nonatomic, strong) UILabel *downloadTitleLabel;
@property (nonatomic, strong) UILabel *downloadDetailLabel;
@property (nonatomic, strong) UIProgressView *downloadProgressView;
@property (nonatomic, assign) BOOL isDownloading;
@end

@implementation K93OPDSViewController

- (instancetype)initWithCatalogList {
    return [self initWithCatalogListForThemeMode:[K93Theme savedGlobalThemeMode]];
}

- (instancetype)initWithCatalogListForThemeMode:(K93ThemeMode)themeMode {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _isRootCatalogList = YES;
        _themeMode = themeMode;
        self.title = @"OPDS Catalogs";
        self.preferredContentSize = CGSizeMake(560.0, 620.0);
    }
    return self;
}

- (instancetype)initWithFeedURL:(NSString *)urlString title:(NSString *)title {
    return [self initWithFeedURL:urlString title:title username:nil password:nil themeMode:[K93Theme savedGlobalThemeMode]];
}

- (instancetype)initWithFeedURL:(NSString *)urlString
                          title:(NSString *)title
                      themeMode:(K93ThemeMode)themeMode {
    return [self initWithFeedURL:urlString title:title username:nil password:nil themeMode:themeMode];
}

- (instancetype)initWithFeedURL:(NSString *)urlString
                          title:(NSString *)title
                       username:(nullable NSString *)username
                       password:(nullable NSString *)password
                      themeMode:(K93ThemeMode)themeMode {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _isRootCatalogList = NO;
        _feedURLString = [urlString copy];
        _authUsername = [username copy];
        _authPassword = [password copy];
        _themeMode = themeMode;
        self.title = title.length > 0 ? title : @"OPDS Feed";
        self.preferredContentSize = CGSizeMake(560.0, 620.0);
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = 64.0;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.tableView registerClass:[K93OPDSRowCell class] forCellReuseIdentifier:@"K93OPDSCell"];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    self.spinner.hidesWhenStopped = YES;

    [self buildStateBackgroundView];
    [self buildDownloadBanner];

    if (self.isRootCatalogList) {
        self.navigationItem.leftBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(dismissSelf)];
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                          target:self
                                                          action:@selector(promptAddCatalogMenu)];
        [self reloadCatalogs];
    } else {
        UIBarButtonItem *authBtn = [[UIBarButtonItem alloc] initWithTitle:@"Login"
                                                                    style:UIBarButtonItemStylePlain
                                                                   target:self
                                                                   action:@selector(promptFeedLogin)];
        UIBarButtonItem *spinBtn = [[UIBarButtonItem alloc] initWithCustomView:self.spinner];
        self.navigationItem.rightBarButtonItems = @[authBtn, spinBtn];

        UIRefreshControl *rc = [[UIRefreshControl alloc] init];
        [rc addTarget:self action:@selector(handlePullToRefresh) forControlEvents:UIControlEventValueChanged];
        self.refreshControl = rc;
        [self loadFeed:self.feedURLString];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleThemeNotification:)
                                                 name:K93ThemeDidChangeNotification
                                               object:nil];
    [self applyTheme];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.isRootCatalogList) {
        [self reloadCatalogs];
    }
    [self applyTheme];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutStateView];
    [self layoutDownloadBanner];
}

- (void)buildStateBackgroundView {
    self.stateContainer = [[UIView alloc] initWithFrame:CGRectZero];

    self.stateTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.stateTitleLabel.font = [UIFont boldSystemFontOfSize:17.0];
    self.stateTitleLabel.textAlignment = NSTextAlignmentCenter;
    self.stateTitleLabel.numberOfLines = 2;
    [self.stateContainer addSubview:self.stateTitleLabel];

    self.stateDetailLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.stateDetailLabel.font = [UIFont systemFontOfSize:13.5];
    self.stateDetailLabel.textAlignment = NSTextAlignmentCenter;
    self.stateDetailLabel.numberOfLines = 4;
    [self.stateContainer addSubview:self.stateDetailLabel];

    self.stateActionButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.stateActionButton.titleLabel.font = [UIFont boldSystemFontOfSize:14.5];
    self.stateActionButton.layer.cornerRadius = 8.0;
    [self.stateActionButton addTarget:self action:@selector(stateActionTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.stateContainer addSubview:self.stateActionButton];

    self.tableView.backgroundView = self.stateContainer;
    self.stateContainer.hidden = YES;
}

- (void)buildDownloadBanner {
    self.downloadBanner = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 320.0, 68.0)];
    self.downloadBanner.layer.borderWidth = 0.5;

    self.downloadTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.downloadTitleLabel.font = [UIFont boldSystemFontOfSize:13.5];
    self.downloadTitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.downloadBanner addSubview:self.downloadTitleLabel];

    self.downloadDetailLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.downloadDetailLabel.font = [UIFont systemFontOfSize:12.0];
    self.downloadDetailLabel.textAlignment = NSTextAlignmentRight;
    [self.downloadBanner addSubview:self.downloadDetailLabel];

    self.downloadProgressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    [self.downloadBanner addSubview:self.downloadProgressView];
}

- (void)layoutStateView {
    CGRect b = self.tableView.bounds;
    self.stateContainer.frame = b;
    CGFloat w = CGRectGetWidth(b);
    CGFloat h = CGRectGetHeight(b);
    CGFloat maxW = MIN(360.0, MAX(200.0, w - 48.0));
    CGFloat x = floor((w - maxW) * 0.5);
    CGFloat midY = floor(h * 0.36);

    self.stateTitleLabel.frame = CGRectMake(x, midY, maxW, 26.0);
    self.stateDetailLabel.frame = CGRectMake(x, midY + 32.0, maxW, 56.0);
    self.stateActionButton.frame = CGRectMake(floor((w - 160.0) * 0.5), midY + 98.0, 160.0, 36.0);
}

- (void)layoutDownloadBanner {
    if (!self.tableView.tableHeaderView) return;
    CGFloat w = CGRectGetWidth(self.tableView.bounds);
    self.downloadBanner.frame = CGRectMake(0.0, 0.0, w, 68.0);
    CGFloat pad = 16.0;
    CGFloat detailW = 140.0;
    self.downloadTitleLabel.frame = CGRectMake(pad, 12.0, MAX(80.0, w - pad * 2.0 - detailW - 8.0), 18.0);
    self.downloadDetailLabel.frame = CGRectMake(w - pad - detailW, 12.0, detailW, 18.0);
    self.downloadProgressView.frame = CGRectMake(pad, 42.0, MAX(80.0, w - pad * 2.0), 4.0);
}

- (void)setThemeMode:(K93ThemeMode)themeMode {
    _themeMode = themeMode;
    if (self.isViewLoaded) {
        [self applyTheme];
    }
}

- (void)handleThemeNotification:(NSNotification *)note {
    (void)note;
    self.themeMode = [K93Theme savedGlobalThemeMode];
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    self.view.backgroundColor = theme.libraryBackgroundColor;
    self.tableView.backgroundColor = theme.libraryBackgroundColor;
    self.tableView.separatorColor = theme.borderColor;
    self.spinner.activityIndicatorViewStyle = theme.isDark ? UIActivityIndicatorViewStyleWhite : UIActivityIndicatorViewStyleGray;
    self.refreshControl.tintColor = theme.accentColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = theme.libraryCardColor;
        bar.tintColor = theme.accentColor;
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: theme.textColor};
    }

    self.stateTitleLabel.textColor = theme.textColor;
    self.stateDetailLabel.textColor = theme.secondaryTextColor;
    self.stateActionButton.backgroundColor = theme.accentColor;
    [self.stateActionButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];

    self.downloadBanner.backgroundColor = theme.libraryCardColor;
    self.downloadBanner.layer.borderColor = theme.borderColor.CGColor;
    self.downloadTitleLabel.textColor = theme.textColor;
    self.downloadDetailLabel.textColor = theme.secondaryTextColor;
    self.downloadProgressView.progressTintColor = theme.accentColor;
    self.downloadProgressView.trackTintColor = theme.progressTrackColor;

    [self.tableView reloadData];
}

- (void)updateEmptyOrErrorState {
    if (self.isRootCatalogList) {
        BOOL empty = (self.catalogs.count == 0);
        self.stateContainer.hidden = !empty;
        if (empty) {
            self.stateTitleLabel.text = @"No OPDS Catalogs";
            self.stateDetailLabel.text = @"Add a Calibre-Web, Komga, Kavita, or public OPDS 1.2 feed to browse and download books directly.";
            [self.stateActionButton setTitle:@"Add Catalog" forState:UIControlStateNormal];
            self.stateActionButton.hidden = NO;
        }
        return;
    }

    if (self.isLoading && !self.feed) {
        self.stateContainer.hidden = NO;
        self.stateTitleLabel.text = @"Loading Catalog...";
        self.stateDetailLabel.text = self.feedURLString ?: @"";
        self.stateActionButton.hidden = YES;
        return;
    }

    if (self.errorMessage.length > 0 && !self.feed) {
        self.stateContainer.hidden = NO;
        self.stateTitleLabel.text = self.lastErrorWasAuthRequired ? @"Sign In Required" : @"Could Not Load Feed";
        self.stateDetailLabel.text = self.errorMessage;
        [self.stateActionButton setTitle:(self.lastErrorWasAuthRequired ? @"Sign In" : @"Retry")
                                forState:UIControlStateNormal];
        self.stateActionButton.hidden = NO;
        return;
    }

    if (self.feed && self.feed.entries.count == 0) {
        self.stateContainer.hidden = NO;
        self.stateTitleLabel.text = @"Empty Catalog";
        self.stateDetailLabel.text = @"This OPDS feed returned no entries.";
        [self.stateActionButton setTitle:@"Reload" forState:UIControlStateNormal];
        self.stateActionButton.hidden = NO;
        return;
    }

    self.stateContainer.hidden = YES;
}

- (void)stateActionTapped {
    if (self.isRootCatalogList) {
        [self promptAddCatalogMenu];
    } else if (self.lastErrorWasAuthRequired) {
        [self promptFeedLogin];
    } else {
        [self loadFeed:self.feedURLString];
    }
}

- (void)handlePullToRefresh {
    [self loadFeed:self.feedURLString];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)reloadCatalogs {
    self.catalogs = [[K93OPDSClient sharedClient] savedCatalogs];
    [self updateEmptyOrErrorState];
    [self.tableView reloadData];
}

- (void)loadFeed:(NSString *)urlString {
    if (urlString.length == 0) return;
    self.isLoading = YES;
    self.errorMessage = nil;
    self.lastErrorWasAuthRequired = NO;
    if (!self.refreshControl.isRefreshing) {
        [self.spinner startAnimating];
    }
    [self updateEmptyOrErrorState];

    NSString *user = self.authUsername;
    NSString *pass = self.authPassword;
    if (user.length == 0 && pass.length == 0) {
        K93OPDSCatalog *matched = [[K93OPDSClient sharedClient] catalogMatchingURL:urlString];
        user = matched.username;
        pass = matched.password;
        if (user.length > 0 || pass.length > 0) {
            self.authUsername = user;
            self.authPassword = pass;
        }
    }

    __weak typeof(self) weakSelf = self;
    [[K93OPDSClient sharedClient] fetchFeedAtURL:urlString
                                        username:user
                                        password:pass
                                      completion:^(K93OPDSFeed * _Nullable feed, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.isLoading = NO;
        [strongSelf.spinner stopAnimating];
        [strongSelf.refreshControl endRefreshing];
        if (error || !feed) {
            strongSelf.errorMessage = error.localizedDescription ?: @"Unable to connect to OPDS catalog.";
            strongSelf.lastErrorWasAuthRequired = (error.code == 401);
            strongSelf.feed = nil;
            [strongSelf updateEmptyOrErrorState];
            [strongSelf.tableView reloadData];
            if (error.code == 401) {
                [strongSelf promptFeedLogin];
            }
            return;
        }
        strongSelf.errorMessage = nil;
        strongSelf.lastErrorWasAuthRequired = NO;
        strongSelf.feed = feed;
        if (feed.title.length > 0) {
            strongSelf.title = feed.title;
        }
        [strongSelf updateEmptyOrErrorState];
        [strongSelf.tableView reloadData];
    }];
}

#pragma mark - Add / Edit Catalog & Basic Auth Prompts

- (void)promptAddCatalogMenu {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Add OPDS Catalog"
                                                                   message:@"Choose a preset or enter a custom OPDS 1.2 feed URL."
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Custom OPDS Catalog..."
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        [weakSelf promptEditCatalogAtIndex:NSNotFound presetName:nil presetURL:nil requiresAuth:NO];
    }]];

    for (K93OPDSCatalog *preset in [K93OPDSClient optionalPresetCatalogs]) {
        [sheet addAction:[UIAlertAction actionWithTitle:preset.name
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            (void)action;
            [weakSelf promptEditCatalogAtIndex:NSNotFound
                                    presetName:preset.name
                                     presetURL:preset.urlString
                                  requiresAuth:preset.requiresAuth];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"Restore Verified Free Defaults"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        [[K93OPDSClient sharedClient] resetDefaultCatalogs];
        [weakSelf reloadCatalogs];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];

    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (pop) {
        pop.barButtonItem = self.navigationItem.rightBarButtonItem;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptEditCatalogAtIndex:(NSUInteger)index
                      presetName:(nullable NSString *)presetName
                       presetURL:(nullable NSString *)presetURL
                    requiresAuth:(BOOL)requiresAuth {
    BOOL isEdit = (index != NSNotFound && index < self.catalogs.count);
    K93OPDSCatalog *existing = isEdit ? self.catalogs[index] : nil;

    NSString *title = isEdit ? @"Edit OPDS Catalog" : (presetName.length > 0 ? presetName : @"Add OPDS Catalog");
    NSString *msg = requiresAuth
        ? @"This catalog requires HTTP Basic Auth credentials (for example, your Patrons email and password)."
        : @"Enter catalog name, OPDS 1.2 URL, and optional HTTP Basic Auth credentials.";

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Catalog Name (e.g. Calibre-Web)";
        tf.text = isEdit ? existing.name : (presetName ?: @"");
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"https://example.org/opds";
        tf.text = isEdit ? existing.urlString : (presetURL ?: @"");
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = requiresAuth ? @"Username or Email (required)" : @"Username (optional)";
        tf.text = isEdit ? (existing.username ?: @"") : @"";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = requiresAuth ? @"Password (optional if email-only)" : @"Password (optional)";
        tf.text = isEdit ? (existing.password ?: @"") : @"";
        tf.secureTextEntry = YES;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];

    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:(isEdit ? @"Save" : @"Add")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        NSString *name = [alert.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *url = [alert.textFields[1].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *user = [alert.textFields[2].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *pass = alert.textFields[3].text ?: @"";
        if (url.length == 0) return;
        if (isEdit) {
            [[K93OPDSClient sharedClient] updateCatalogAtIndex:index
                                                          name:name
                                                     urlString:url
                                                      username:user
                                                      password:pass];
        } else {
            [[K93OPDSClient sharedClient] addCatalogWithName:name
                                                   urlString:url
                                                    username:user
                                                    password:pass];
        }
        [weakSelf reloadCatalogs];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)promptFeedLogin {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"OPDS Login"
                                                                   message:[NSString stringWithFormat:@"Enter HTTP Basic Auth credentials for %@.", self.title ?: @"this catalog"]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Username or Email";
        tf.text = self.authUsername ?: @"";
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Password";
        tf.text = self.authPassword ?: @"";
        tf.secureTextEntry = YES;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];

    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Sign In" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        NSString *user = [alert.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *pass = alert.textFields[1].text ?: @"";
        weakSelf.authUsername = user.length > 0 ? user : nil;
        weakSelf.authPassword = pass.length > 0 ? pass : nil;
        if (weakSelf.feedURLString.length > 0) {
            [[K93OPDSClient sharedClient] updateCredentialsForURL:weakSelf.feedURLString
                                                         username:weakSelf.authUsername
                                                         password:weakSelf.authPassword];
            [weakSelf loadFeed:weakSelf.feedURLString];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UITableViewDataSource

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if (self.isRootCatalogList) {
        return (NSInteger)self.catalogs.count;
    }
    if (!self.feed || self.feed.entries.count == 0) {
        return 0;
    }
    NSInteger count = (NSInteger)self.feed.entries.count;
    if (self.feed.nextPageURL.length > 0) count += 1;
    return count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93OPDSRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"K93OPDSCell" forIndexPath:indexPath];
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    cell.backgroundColor = theme.libraryCardColor;
    cell.contentView.backgroundColor = theme.libraryCardColor;
    cell.titleLabel.textColor = theme.textColor;
    cell.subtitleLabel.textColor = theme.secondaryTextColor;
    cell.showsFormatPill = NO;

    if (self.isRootCatalogList) {
        K93OPDSCatalog *cat = self.catalogs[(NSUInteger)indexPath.row];
        cell.titleLabel.text = cat.name;
        if (cat.hasCredentials) {
            cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ (Auth: %@)",
                                       cat.urlString, cat.username.length > 0 ? cat.username : @"set"];
        } else if (cat.requiresAuth) {
            cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ (Login required)", cat.urlString];
        } else {
            cell.subtitleLabel.text = cat.urlString;
        }
        cell.accessoryType = UITableViewCellAccessoryDetailDisclosureButton;
        return cell;
    }

    if ((NSUInteger)indexPath.row >= self.feed.entries.count) {
        cell.titleLabel.text = @"Next Page >";
        cell.titleLabel.textColor = theme.accentColor;
        cell.subtitleLabel.text = self.feed.nextPageURL;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    K93OPDSEntry *entry = self.feed.entries[(NSUInteger)indexPath.row];
    K93OPDSLink *acq = [entry primaryAcquisitionLink];
    cell.titleLabel.text = entry.title;
    if (acq) {
        NSString *fmt = acq.suggestedExtension.uppercaseString;
        cell.subtitleLabel.text = entry.author.length > 0 ? entry.author : @"Tap to download to library";
        cell.formatPill.text = fmt.length > 0 ? fmt : @"BOOK";
        cell.formatPill.backgroundColor = k93_opds_badgeColorForExt(fmt);
        cell.showsFormatPill = YES;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        cell.subtitleLabel.text = entry.author.length > 0 ? entry.author : (entry.summary.length > 0 ? entry.summary : @"Browse section");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    return self.isRootCatalogList;
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (self.isRootCatalogList && editingStyle == UITableViewCellEditingStyleDelete) {
        [[K93OPDSClient sharedClient] removeCatalogAtIndex:(NSUInteger)indexPath.row];
        [self reloadCatalogs];
    }
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (self.isRootCatalogList && (NSUInteger)indexPath.row < self.catalogs.count) {
        K93OPDSCatalog *cat = self.catalogs[(NSUInteger)indexPath.row];
        [self promptEditCatalogAtIndex:(NSUInteger)indexPath.row
                            presetName:cat.name
                             presetURL:cat.urlString
                          requiresAuth:cat.requiresAuth];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (self.isRootCatalogList) {
        K93OPDSCatalog *cat = self.catalogs[(NSUInteger)indexPath.row];
        K93OPDSViewController *vc = [[K93OPDSViewController alloc] initWithFeedURL:cat.urlString
                                                                             title:cat.name
                                                                          username:cat.username
                                                                          password:cat.password
                                                                         themeMode:self.themeMode];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }

    if (!self.feed || self.feed.entries.count == 0) return;

    if ((NSUInteger)indexPath.row >= self.feed.entries.count) {
        if (self.feed.nextPageURL.length > 0) {
            K93OPDSViewController *vc = [[K93OPDSViewController alloc] initWithFeedURL:self.feed.nextPageURL
                                                                                 title:self.title
                                                                              username:self.authUsername
                                                                              password:self.authPassword
                                                                             themeMode:self.themeMode];
            [self.navigationController pushViewController:vc animated:YES];
        }
        return;
    }

    K93OPDSEntry *entry = self.feed.entries[(NSUInteger)indexPath.row];
    K93OPDSLink *acq = [entry primaryAcquisitionLink];
    if (acq) {
        [self downloadEntry:entry link:acq];
        return;
    }
    K93OPDSLink *nav = [entry primaryNavigationLink];
    if (nav) {
        K93OPDSViewController *vc = [[K93OPDSViewController alloc] initWithFeedURL:nav.href
                                                                             title:entry.title
                                                                          username:self.authUsername
                                                                          password:self.authPassword
                                                                         themeMode:self.themeMode];
        [self.navigationController pushViewController:vc animated:YES];
    }
}

- (void)showDownloadBannerForTitle:(NSString *)title {
    self.downloadTitleLabel.text = [NSString stringWithFormat:@"Downloading %@", title ?: @"Book"];
    self.downloadDetailLabel.text = @"Starting...";
    self.downloadProgressView.progress = 0.0f;
    self.tableView.tableHeaderView = self.downloadBanner;
    [self layoutDownloadBanner];
}

- (void)hideDownloadBannerAfterDelay:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.isDownloading) return;
        strongSelf.tableView.tableHeaderView = nil;
    });
}

- (void)downloadEntry:(K93OPDSEntry *)entry link:(K93OPDSLink *)link {
    if (self.isDownloading) return;
    self.isDownloading = YES;
    [self showDownloadBannerForTitle:entry.title];

    NSString *destDir = [K93LibraryManager sharedManager].rootDirectory;
    [[K93LibraryManager sharedManager] ensureDirectoriesExist];

    __weak typeof(self) weakSelf = self;
    [[K93OPDSClient sharedClient] downloadEntry:entry
                                           link:link
                                       username:self.authUsername
                                       password:self.authPassword
                                  intoDirectory:destDir
                                       progress:^(int64_t bytesReceived, int64_t expectedBytes) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (expectedBytes > 0) {
            float frac = (float)((double)bytesReceived / (double)expectedBytes);
            strongSelf.downloadProgressView.progress = MIN(1.0f, MAX(0.0f, frac));
            strongSelf.downloadDetailLabel.text = [NSString stringWithFormat:@"%d%% - %@",
                                                   (int)(frac * 100.0f), k93_opds_formatBytes(bytesReceived)];
        } else {
            strongSelf.downloadProgressView.progress = 0.35f;
            strongSelf.downloadDetailLabel.text = k93_opds_formatBytes(bytesReceived);
        }
    } completion:^(NSString * _Nullable savedPath, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.isDownloading = NO;
        if (savedPath && !error) {
            [[K93LibraryManager sharedManager] refreshBookAtPath:savedPath];
            strongSelf.downloadTitleLabel.text = [NSString stringWithFormat:@"Added: %@", savedPath.lastPathComponent];
            strongSelf.downloadDetailLabel.text = @"100%";
            strongSelf.downloadProgressView.progress = 1.0f;
            strongSelf.downloadProgressView.progressTintColor = [UIColor colorWithRed:0.13 green:0.62 blue:0.41 alpha:1.0];
            [strongSelf hideDownloadBannerAfterDelay:2.4];
        } else {
            strongSelf.tableView.tableHeaderView = nil;
            UIAlertController *fail =
                [UIAlertController alertControllerWithTitle:@"Download Failed"
                                                    message:error.localizedDescription ?: @"Unknown network error while downloading book."
                                             preferredStyle:UIAlertControllerStyleAlert];
            [fail addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [strongSelf presentViewController:fail animated:YES completion:nil];
        }
    }];
}

@end
