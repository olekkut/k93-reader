#import "K93DictionaryViewController.h"
#import "../net/K93DictionaryService.h"
#import "../engines/K93StarDictManager.h"
#import "K93ModalDismissHelper.h"
#import "K93OverlayViewController.h"
#import "K93Theme.h"

static void k93_applyKeyboardAppearanceToSearchBar(UISearchBar *searchBar, BOOL isDark) {
    if (!searchBar) return;
    UIKeyboardAppearance appearance = isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    searchBar.keyboardAppearance = appearance;
    for (UIView *sub in searchBar.subviews) {
        if ([sub isKindOfClass:[UITextField class]]) {
            ((UITextField *)sub).keyboardAppearance = appearance;
        }
        for (UIView *child in sub.subviews) {
            if ([child isKindOfClass:[UITextField class]]) {
                ((UITextField *)child).keyboardAppearance = appearance;
            }
        }
    }
}

#pragma mark - In-Modal Live WikDict Browser (Popular 8 + All Languages 452)

@interface K93WikDictBrowserViewController : UIViewController <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>
@property (nonatomic, assign) K93ThemeMode themeMode;
@property (nonatomic, copy, nullable) void (^onDictionaryInstalled)(NSString * _Nullable basename);

@property (nonatomic, strong) UIView *headerControlsView;
@property (nonatomic, strong) UISegmentedControl *tabSegment;
@property (nonatomic, strong) UIView *filterContainer;
@property (nonatomic, strong) UITextField *filterField;
@property (nonatomic, strong) UIView *statusBanner;
@property (nonatomic, strong) UILabel *statusBannerLabel;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) UIActivityIndicatorView *loadingSpinner;

@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *popularEntries;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *filteredAllEntries;
@property (nonatomic, assign) NSUInteger totalAllCount;
@property (nonatomic, assign) BOOL isFetchingIndex;
@property (nonatomic, assign) BOOL isDownloading;
@property (nonatomic, copy, nullable) NSString *downloadingPair;
@property (nonatomic, copy, nullable) NSString *indexErrorMessage;
@end

@implementation K93WikDictBrowserViewController

- (instancetype)initWithThemeMode:(K93ThemeMode)themeMode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _themeMode = themeMode;
        _popularEntries = @[];
        _filteredAllEntries = @[];
        self.title = @"Free Dictionaries";
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _filterField.delegate = nil;
    _tableView.dataSource = nil;
    _tableView.delegate = nil;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.edgesForExtendedLayout = UIRectEdgeNone;

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Refresh"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(refreshLiveIndexTapped)];

    [self buildUI];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleThemeNotification:)
                                                 name:K93ThemeDidChangeNotification
                                               object:nil];

    [self reloadPopularData];
    [self reloadFilteredAllFromCache];
    [self applyTheme];
    [self fetchLiveIndexForceRefresh:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTheme];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
}

- (void)handleThemeNotification:(NSNotification *)note {
    (void)note;
    self.themeMode = [K93Theme savedGlobalThemeMode];
    [self applyTheme];
}

- (void)buildUI {
    self.headerControlsView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.headerControlsView];

    self.tabSegment = [[UISegmentedControl alloc] initWithItems:@[@"Popular (8)", @"All Languages (452)"]];
    self.tabSegment.selectedSegmentIndex = 0;
    [self.tabSegment addTarget:self action:@selector(tabChanged:) forControlEvents:UIControlEventValueChanged];
    [self.headerControlsView addSubview:self.tabSegment];

    self.filterContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.filterContainer.layer.cornerRadius = 8.0;
    self.filterContainer.layer.borderWidth = 1.0;
    [self.headerControlsView addSubview:self.filterContainer];

    self.filterField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.filterField.font = [UIFont systemFontOfSize:14.0];
    self.filterField.placeholder = @"Filter language, code, or native name (e.g. Polski, ru-pl)...";
    self.filterField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.filterField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.filterField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.filterField.returnKeyType = UIReturnKeySearch;
    self.filterField.delegate = self;
    [self.filterField addTarget:self action:@selector(filterTextChanged:) forControlEvents:UIControlEventEditingChanged];
    [self.filterContainer addSubview:self.filterField];

    self.statusBanner = [[UIView alloc] initWithFrame:CGRectZero];
    self.statusBanner.hidden = YES;
    self.statusBanner.layer.borderWidth = 1.0;
    [self.view addSubview:self.statusBanner];

    self.statusBannerLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusBannerLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    self.statusBannerLabel.textAlignment = NSTextAlignmentCenter;
    self.statusBannerLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.statusBanner addSubview:self.statusBannerLabel];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 58.0;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.tableView];

    UIView *bg = [[UIView alloc] initWithFrame:CGRectZero];
    self.loadingSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    self.loadingSpinner.hidesWhenStopped = YES;
    [bg addSubview:self.loadingSpinner];

    self.emptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.emptyLabel.font = [UIFont systemFontOfSize:13.5];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.numberOfLines = 4;
    [bg addSubview:self.emptyLabel];

    self.tableView.backgroundView = bg;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    CGFloat w = floor(CGRectGetWidth(b));
    CGFloat h = floor(CGRectGetHeight(b));

    BOOL showFilter = (self.tabSegment.selectedSegmentIndex == 1);
    CGFloat headerH = showFilter ? 96.0 : 48.0;
    self.headerControlsView.frame = CGRectMake(0.0, 0.0, w, headerH);
    self.tabSegment.frame = CGRectMake(16.0, 9.0, MAX(120.0, w - 32.0), 30.0);

    self.filterContainer.hidden = !showFilter;
    if (showFilter) {
        self.filterContainer.frame = CGRectMake(16.0, 48.0, MAX(120.0, w - 32.0), 38.0);
        self.filterField.frame = CGRectMake(10.0, 2.0, MAX(80.0, CGRectGetWidth(self.filterContainer.bounds) - 20.0), 34.0);
    }

    CGFloat bannerH = self.statusBanner.hidden ? 0.0 : 34.0;
    self.statusBanner.frame = CGRectMake(0.0, headerH, w, bannerH);
    self.statusBannerLabel.frame = CGRectMake(14.0, 0.0, MAX(40.0, w - 28.0), bannerH);

    CGFloat tableY = headerH + bannerH;
    self.tableView.frame = CGRectMake(0.0, tableY, w, MAX(0.0, h - tableY));

    UIView *bg = self.tableView.backgroundView;
    bg.frame = self.tableView.bounds;
    CGFloat bgW = CGRectGetWidth(bg.bounds);
    CGFloat bgH = CGRectGetHeight(bg.bounds);
    self.loadingSpinner.center = CGPointMake(floor(bgW * 0.5), floor(bgH * 0.34));
    self.emptyLabel.frame = CGRectMake(24.0, floor(bgH * 0.34) + 22.0, MAX(120.0, bgW - 48.0), 80.0);
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    self.view.backgroundColor = theme.libraryBackgroundColor;
    self.headerControlsView.backgroundColor = theme.libraryCardColor;
    self.tabSegment.tintColor = theme.accentColor;

    self.filterContainer.backgroundColor = theme.libraryBackgroundColor;
    self.filterContainer.layer.borderColor = theme.borderColor.CGColor;
    self.filterField.textColor = theme.textColor;
    self.filterField.tintColor = theme.accentColor;
    self.filterField.keyboardAppearance = theme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    self.filterField.attributedPlaceholder =
        [[NSAttributedString alloc] initWithString:(self.filterField.placeholder ?: @"")
                                        attributes:@{NSForegroundColorAttributeName: theme.secondaryTextColor}];

    self.statusBanner.backgroundColor = theme.libraryCardColor;
    self.statusBanner.layer.borderColor = theme.borderColor.CGColor;
    self.statusBannerLabel.textColor = theme.accentColor;

    self.tableView.backgroundColor = theme.libraryBackgroundColor;
    self.tableView.separatorColor = theme.borderColor;
    self.emptyLabel.textColor = theme.secondaryTextColor;
    self.loadingSpinner.activityIndicatorViewStyle = theme.isDark ? UIActivityIndicatorViewStyleWhite : UIActivityIndicatorViewStyleGray;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = theme.libraryCardColor;
        bar.tintColor = theme.accentColor;
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: theme.textColor};
    }

    [self.tableView reloadData];
}

#pragma mark - Data & Live Index

- (void)reloadPopularData {
    self.popularEntries = [[K93StarDictManager sharedManager] wikDictCatalogWithStatus];
}

- (void)reloadFilteredAllFromCache {
    K93StarDictManager *mgr = [K93StarDictManager sharedManager];
    self.totalAllCount = [mgr cachedWikDictIndexCount];
    NSString *q = self.filterField.text ?: @"";
    self.filteredAllEntries = [mgr cachedWikDictAllEntriesWithQuery:q];
    [self updateAllTabTitle];
    [self updateEmptyState];
}

- (void)updateAllTabTitle {
    NSUInteger displayCount = (self.totalAllCount > 0) ? self.totalAllCount : 452;
    NSString *title = [NSString stringWithFormat:@"All Languages (%lu)", (unsigned long)displayCount];
    [self.tabSegment setTitle:title forSegmentAtIndex:1];
}

- (void)updateEmptyState {
    BOOL isAllTab = (self.tabSegment.selectedSegmentIndex == 1);
    if (!isAllTab) {
        [self.loadingSpinner stopAnimating];
        self.emptyLabel.text = @"";
        self.emptyLabel.hidden = YES;
        return;
    }

    if (self.isFetchingIndex && self.filteredAllEntries.count == 0) {
        [self.loadingSpinner startAnimating];
        self.emptyLabel.hidden = NO;
        self.emptyLabel.text = @"Loading live WikDict index (452 language pairs)...";
        return;
    }

    [self.loadingSpinner stopAnimating];
    if (self.filteredAllEntries.count > 0) {
        self.emptyLabel.hidden = YES;
        self.emptyLabel.text = @"";
    } else if (self.indexErrorMessage.length > 0 && self.totalAllCount == 0) {
        self.emptyLabel.hidden = NO;
        self.emptyLabel.text = [NSString stringWithFormat:@"Unable to load live WikDict directory.\n%@", self.indexErrorMessage];
    } else if (self.filterField.text.length > 0) {
        self.emptyLabel.hidden = NO;
        self.emptyLabel.text = @"No matching WikDict language pairs found.";
    } else {
        self.emptyLabel.hidden = NO;
        self.emptyLabel.text = @"Tap Refresh to load the live WikDict catalog.";
    }
}

- (void)fetchLiveIndexForceRefresh:(BOOL)forceRefresh {
    if (self.isFetchingIndex) return;
    self.isFetchingIndex = YES;
    self.indexErrorMessage = nil;
    [self updateEmptyState];

    __weak typeof(self) weakSelf = self;
    [[K93StarDictManager sharedManager] fetchWikDictIndexForceRefresh:forceRefresh
                                                           completion:^(NSArray<NSDictionary<NSString *, id> *> *entries,
                                                                        BOOL fromCache,
                                                                        NSError * _Nullable error) {
        (void)entries;
        (void)fromCache;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.isFetchingIndex = NO;
        if (error) {
            s.indexErrorMessage = error.localizedDescription;
        } else {
            s.indexErrorMessage = nil;
        }
        [s reloadPopularData];
        [s reloadFilteredAllFromCache];
        [s.tableView reloadData];
    }];
}

- (void)refreshLiveIndexTapped {
    [self.filterField resignFirstResponder];
    [self fetchLiveIndexForceRefresh:YES];
}

- (void)tabChanged:(UISegmentedControl *)sender {
    if (sender.selectedSegmentIndex == 0) {
        [self.filterField resignFirstResponder];
        [self reloadPopularData];
    } else {
        [self reloadFilteredAllFromCache];
        if (self.totalAllCount == 0 && !self.isFetchingIndex) {
            [self fetchLiveIndexForceRefresh:NO];
        }
    }
    [self.view setNeedsLayout];
    [self.tableView reloadData];
}

- (void)filterTextChanged:(UITextField *)field {
    (void)field;
    [self reloadFilteredAllFromCache];
    [self.tableView reloadData];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (NSArray<NSDictionary<NSString *, id> *> *)activeEntries {
    return (self.tabSegment.selectedSegmentIndex == 0) ? self.popularEntries : self.filteredAllEntries;
}

- (void)startDownloadForEntry:(NSDictionary<NSString *, id> *)entry {
    NSString *pair = entry[@"pair"] ?: @"";
    NSString *title = entry[@"title"] ?: pair;
    if (pair.length == 0) return;

    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    if (self.isDownloading) {
        [K93ThemedAlertController presentNoticeFrom:self
                                              title:@"Download in Progress"
                                            message:@"Please wait for the active WikDict download and indexing to finish."
                                            okTitle:@"OK"
                                              theme:theme
                                         completion:nil];
        return;
    }

    [self.filterField resignFirstResponder];
    self.isDownloading = YES;
    self.downloadingPair = pair;
    self.statusBanner.hidden = NO;
    self.statusBannerLabel.text = [NSString stringWithFormat:@"Downloading %@ (%@)...", pair.uppercaseString, title];
    [self.view setNeedsLayout];
    [self.tableView reloadData];

    __weak typeof(self) weakSelf = self;
    [[K93StarDictManager sharedManager] downloadWikDictPair:pair
                                                   progress:^(int64_t bytesReceived, int64_t expectedBytes) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        double recMB = (double)bytesReceived / (1024.0 * 1024.0);
        if (expectedBytes > 0) {
            double expMB = (double)expectedBytes / (1024.0 * 1024.0);
            if (bytesReceived >= expectedBytes) {
                s.statusBannerLabel.text = [NSString stringWithFormat:@"Extracting & indexing %@...", pair.uppercaseString];
            } else {
                s.statusBannerLabel.text = [NSString stringWithFormat:@"Downloading %@: %.1f / %.1f MB", pair.uppercaseString, recMB, expMB];
            }
        } else {
            s.statusBannerLabel.text = [NSString stringWithFormat:@"Downloading %@: %.1f MB", pair.uppercaseString, recMB];
        }
    }
                                                 completion:^(BOOL success, NSString * _Nullable installedBasename, NSError * _Nullable error) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.isDownloading = NO;
        s.downloadingPair = nil;
        if (success) {
            s.statusBannerLabel.text = [NSString stringWithFormat:@"Installed offline dictionary: %@", installedBasename ?: pair.uppercaseString];
            [s reloadPopularData];
            [s reloadFilteredAllFromCache];
            [s.tableView reloadData];
            if (s.onDictionaryInstalled) {
                s.onDictionaryInstalled(installedBasename);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!weakSelf.isDownloading) {
                    weakSelf.statusBanner.hidden = YES;
                    [weakSelf.view setNeedsLayout];
                }
            });
        } else {
            s.statusBanner.hidden = YES;
            [s.view setNeedsLayout];
            [s.tableView reloadData];
            [K93ThemedAlertController presentNoticeFrom:s
                                                  title:@"WikDict Download Failed"
                                                message:(error.localizedDescription ?: @"Unable to download dictionary.")
                                                okTitle:@"OK"
                                                  theme:[K93Theme themeForMode:s.themeMode]
                                             completion:nil];
        }
    }];
}

- (void)getButtonTapped:(UIButton *)sender {
    NSInteger row = sender.tag;
    NSArray<NSDictionary<NSString *, id> *> *list = [self activeEntries];
    if (row >= 0 && (NSUInteger)row < list.count) {
        [self startDownloadForEntry:list[(NSUInteger)row]];
    }
}

#pragma mark - UITableViewDataSource & Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)[self activeEntries].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const cellId = @"K93WikDictRowCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellId];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.frame = CGRectMake(0.0, 0.0, 82.0, 32.0);
        btn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
        btn.layer.cornerRadius = 16.0;
        btn.layer.borderWidth = 1.0;
        [btn addTarget:self action:@selector(getButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        cell.accessoryView = btn;
    }

    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    cell.backgroundColor = theme.libraryCardColor;
    cell.contentView.backgroundColor = theme.libraryCardColor;
    cell.textLabel.textColor = theme.textColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    cell.detailTextLabel.textColor = theme.secondaryTextColor;
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12.0];

    NSArray<NSDictionary<NSString *, id> *> *list = [self activeEntries];
    NSDictionary<NSString *, id> *entry = list[(NSUInteger)indexPath.row];
    NSString *pair = entry[@"pair"] ?: @"";
    NSString *title = entry[@"title"] ?: pair;
    NSString *nativeTitle = entry[@"nativeTitle"] ?: @"";
    NSString *sizeStr = entry[@"sizeStr"] ?: @"";
    NSString *dateStr = entry[@"date"] ?: @"";
    BOOL installed = [entry[@"installed"] boolValue];
    BOOL isThisDownloading = (self.isDownloading && [self.downloadingPair isEqualToString:pair]);

    cell.textLabel.text = title;

    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (pair.length > 0) [meta addObject:pair.uppercaseString];
    if (nativeTitle.length > 0) [meta addObject:nativeTitle];
    if (sizeStr.length > 0) [meta addObject:sizeStr];
    if (dateStr.length > 0) [meta addObject:dateStr];
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" | "];

    UIButton *btn = (UIButton *)cell.accessoryView;
    btn.tag = indexPath.row;
    if (isThisDownloading) {
        [btn setTitle:@"..." forState:UIControlStateNormal];
        btn.backgroundColor = theme.libraryChipBackgroundColor;
        btn.layer.borderColor = theme.borderColor.CGColor;
        [btn setTitleColor:theme.secondaryTextColor forState:UIControlStateNormal];
        btn.enabled = NO;
    } else if (installed) {
        [btn setTitle:@"Installed" forState:UIControlStateNormal];
        btn.backgroundColor = [UIColor clearColor];
        btn.layer.borderColor = theme.borderColor.CGColor;
        [btn setTitleColor:theme.secondaryTextColor forState:UIControlStateNormal];
        btn.enabled = YES;
    } else {
        [btn setTitle:@"Get" forState:UIControlStateNormal];
        btn.backgroundColor = theme.accentColor;
        btn.layer.borderColor = theme.accentColor.CGColor;
        [btn setTitleColor:theme.onAccentButtonColor forState:UIControlStateNormal];
        btn.enabled = YES;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSArray<NSDictionary<NSString *, id> *> *list = [self activeEntries];
    if ((NSUInteger)indexPath.row < list.count) {
        [self startDownloadForEntry:list[(NSUInteger)indexPath.row]];
    }
}

@end

#pragma mark - K93DictionaryViewController

@interface K93DictionaryViewController () <UISearchBarDelegate, UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy, nullable) NSString *initialWord;
@property (nonatomic, copy, nullable) NSString *selectedLanguage;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UISegmentedControl *langSegment;
@property (nonatomic, strong) UIView *controlsBar;
@property (nonatomic, strong) UITableView *tableView;

@property (nonatomic, strong) UIView *headerCard;
@property (nonatomic, strong) UILabel *wordLabel;
@property (nonatomic, strong) UILabel *phoneticLabel;
@property (nonatomic, strong) UILabel *statusBadgeLabel;
@property (nonatomic, strong) UILabel *metaLabel;

@property (nonatomic, strong) UIView *stateView;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *stateTitleLabel;
@property (nonatomic, strong) UILabel *stateDetailLabel;
@property (nonatomic, strong) UIButton *retryButton;
@property (nonatomic, strong) UIButton *freeDictsButton;
@property (nonatomic, strong) UIView *downloadBanner;
@property (nonatomic, strong) UILabel *downloadBannerLabel;

@property (nonatomic, strong, nullable) K93DictionaryEntry *currentEntry;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic, assign) BOOL isLoading;
@property (nonatomic, assign) BOOL isDownloadingDict;
@property (nonatomic, assign) NSUInteger lookupGeneration;
@end

@implementation K93DictionaryViewController

+ (void)presentFromViewController:(UIViewController *)presenter
                      initialWord:(nullable NSString *)word
                        themeMode:(K93ThemeMode)themeMode {
    if (!presenter) return;
    K93DictionaryViewController *vc = [[K93DictionaryViewController alloc] initWithInitialWord:word
                                                                                      language:@"auto"
                                                                                     themeMode:themeMode];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [presenter presentViewController:nav animated:YES completion:nil];
}

- (instancetype)initWithInitialWord:(nullable NSString *)word {
    return [self initWithInitialWord:word language:@"auto" themeMode:[K93Theme savedGlobalThemeMode]];
}

- (instancetype)initWithInitialWord:(nullable NSString *)word
                           language:(nullable NSString *)language
                          themeMode:(K93ThemeMode)themeMode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _initialWord = [word copy];
        _selectedLanguage = language.length > 0 ? [language.lowercaseString copy] : @"auto";
        _themeMode = themeMode;
        self.title = @"Dictionary";
        self.preferredContentSize = CGSizeMake(540.0, 620.0);
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _searchBar.delegate = nil;
    _tableView.dataSource = nil;
    _tableView.delegate = nil;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.edgesForExtendedLayout = UIRectEdgeNone;

    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(dismissSelf)];
    UIBarButtonItem *clearItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Clear Cache"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(promptClearCache)];
    UIBarButtonItem *freeDictsItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Free Dicts"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(presentWikDictBrowser)];
    self.navigationItem.rightBarButtonItems = @[clearItem, freeDictsItem];

    [self buildControlsBar];
    [self buildDownloadBanner];
    [self buildTableView];
    [self buildHeaderCard];
    [self buildStateView];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleThemeNotification:)
                                                 name:K93ThemeDidChangeNotification
                                               object:nil];
    [self applyTheme];

    if (self.initialWord.length > 0) {
        self.searchBar.text = self.initialWord;
        [self performLookupForWord:self.initialWord];
    } else {
        [self updateUIState];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTheme];
    if (!self.isLoading && !self.currentEntry) {
        [self updateUIState];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
}

- (void)buildDownloadBanner {
    self.downloadBanner = [[UIView alloc] initWithFrame:CGRectZero];
    self.downloadBanner.hidden = YES;
    self.downloadBanner.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;

    self.downloadBannerLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.downloadBannerLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    self.downloadBannerLabel.textAlignment = NSTextAlignmentCenter;
    self.downloadBannerLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.downloadBanner addSubview:self.downloadBannerLabel];
    [self.view addSubview:self.downloadBanner];
}

- (void)buildControlsBar {
    self.controlsBar = [[UIView alloc] initWithFrame:CGRectZero];

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    self.searchBar.placeholder = @"Look up word (EN / PL / RU)...";
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchBar.delegate = self;
    [self.controlsBar addSubview:self.searchBar];

    self.langSegment = [[UISegmentedControl alloc] initWithItems:@[@"Auto", @"EN", @"PL", @"RU"]];
    self.langSegment.selectedSegmentIndex = [self segmentIndexForLanguage:self.selectedLanguage];
    [self.langSegment addTarget:self action:@selector(languageSegmentChanged:) forControlEvents:UIControlEventValueChanged];
    [self.controlsBar addSubview:self.langSegment];

    [self.view addSubview:self.controlsBar];
}

- (void)buildTableView {
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.tableView];
}

- (void)buildHeaderCard {
    self.headerCard = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 320.0, 92.0)];

    self.wordLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.wordLabel.font = [UIFont boldSystemFontOfSize:24.0];
    self.wordLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.headerCard addSubview:self.wordLabel];

    self.phoneticLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.phoneticLabel.font = [UIFont systemFontOfSize:15.0];
    self.phoneticLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.headerCard addSubview:self.phoneticLabel];

    self.statusBadgeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusBadgeLabel.font = [UIFont boldSystemFontOfSize:10.5];
    self.statusBadgeLabel.textColor = [UIColor whiteColor];
    self.statusBadgeLabel.textAlignment = NSTextAlignmentCenter;
    self.statusBadgeLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.statusBadgeLabel.layer.cornerRadius = 5.0;
    self.statusBadgeLabel.clipsToBounds = YES;
    [self.headerCard addSubview:self.statusBadgeLabel];

    self.metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.metaLabel.font = [UIFont systemFontOfSize:12.0];
    self.metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.headerCard addSubview:self.metaLabel];
}

- (void)buildStateView {
    self.stateView = [[UIView alloc] initWithFrame:CGRectZero];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    self.spinner.hidesWhenStopped = YES;
    [self.stateView addSubview:self.spinner];

    self.stateTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.stateTitleLabel.font = [UIFont boldSystemFontOfSize:17.0];
    self.stateTitleLabel.textAlignment = NSTextAlignmentCenter;
    self.stateTitleLabel.numberOfLines = 2;
    [self.stateView addSubview:self.stateTitleLabel];

    self.stateDetailLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.stateDetailLabel.font = [UIFont systemFontOfSize:13.5];
    self.stateDetailLabel.textAlignment = NSTextAlignmentCenter;
    self.stateDetailLabel.numberOfLines = 4;
    [self.stateView addSubview:self.stateDetailLabel];

    self.retryButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.retryButton.titleLabel.font = [UIFont boldSystemFontOfSize:14.5];
    self.retryButton.layer.cornerRadius = 8.0;
    [self.retryButton setTitle:@"Retry" forState:UIControlStateNormal];
    [self.retryButton addTarget:self action:@selector(retryTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.stateView addSubview:self.retryButton];

    self.freeDictsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.freeDictsButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.5];
    self.freeDictsButton.layer.cornerRadius = 8.0;
    self.freeDictsButton.layer.borderWidth = 1.0;
    [self.freeDictsButton setTitle:@"Get Free Dictionaries" forState:UIControlStateNormal];
    [self.freeDictsButton addTarget:self action:@selector(presentWikDictBrowser) forControlEvents:UIControlEventTouchUpInside];
    [self.stateView addSubview:self.freeDictsButton];

    self.tableView.backgroundView = self.stateView;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    CGFloat w = CGRectGetWidth(b);
    CGFloat h = CGRectGetHeight(b);

    CGFloat barH = 92.0;
    self.controlsBar.frame = CGRectMake(0.0, 0.0, w, barH);
    self.searchBar.frame = CGRectMake(8.0, 4.0, w - 16.0, 44.0);
    self.langSegment.frame = CGRectMake(16.0, 52.0, w - 32.0, 30.0);

    CGFloat bannerH = self.downloadBanner.hidden ? 0.0 : 34.0;
    self.downloadBanner.frame = CGRectMake(0.0, barH, w, bannerH);
    self.downloadBannerLabel.frame = CGRectMake(14.0, 0.0, MAX(40.0, w - 28.0), bannerH);

    self.tableView.frame = CGRectMake(0.0, barH + bannerH, w, MAX(0.0, h - barH - bannerH));
    [self layoutHeaderCard];
    [self layoutStateView];
}

- (void)layoutHeaderCard {
    if (!self.tableView.tableHeaderView) return;
    CGFloat w = CGRectGetWidth(self.tableView.bounds);
    CGFloat pad = 16.0;
    CGFloat maxBadgeW = floor(MAX(104.0, w * 0.52));
    NSString *badgeText = self.statusBadgeLabel.text ?: @"";
    CGSize badgeFit = [badgeText sizeWithAttributes:@{NSFontAttributeName: self.statusBadgeLabel.font}];
    CGFloat badgeW = MIN(maxBadgeW, MAX(104.0, ceil(badgeFit.width) + 16.0));
    self.headerCard.frame = CGRectMake(0.0, 0.0, w, 92.0);
    self.wordLabel.frame = CGRectMake(pad, 14.0, MAX(96.0, w - pad * 2.0 - badgeW - 8.0), 30.0);
    self.statusBadgeLabel.frame = CGRectMake(w - pad - badgeW, 18.0, badgeW, 22.0);
    self.phoneticLabel.frame = CGRectMake(pad, 46.0, w - pad * 2.0, 20.0);
    self.metaLabel.frame = CGRectMake(pad, 68.0, w - pad * 2.0, 16.0);
}

- (void)layoutStateView {
    CGRect b = self.tableView.bounds;
    self.stateView.frame = b;
    CGFloat w = CGRectGetWidth(b);
    CGFloat h = CGRectGetHeight(b);
    CGFloat maxW = MIN(360.0, MAX(200.0, w - 48.0));
    CGFloat x = floor((w - maxW) * 0.5);
    CGFloat topY = floor(h * 0.30);

    self.spinner.center = CGPointMake(floor(w * 0.5), topY - 14.0);
    self.stateTitleLabel.frame = CGRectMake(x, topY + 8.0, maxW, 26.0);
    self.stateDetailLabel.frame = CGRectMake(x, topY + 40.0, maxW, 60.0);
    self.retryButton.frame = CGRectMake(floor((w - 140.0) * 0.5), topY + 110.0, 140.0, 44.0);
    CGFloat freeY = self.retryButton.hidden ? (topY + 110.0) : (topY + 162.0);
    self.freeDictsButton.frame = CGRectMake(floor((w - 220.0) * 0.5), freeY, 220.0, 44.0);
}

- (NSInteger)segmentIndexForLanguage:(NSString *)lang {
    NSString *l = lang.lowercaseString ?: @"auto";
    if ([l isEqualToString:@"en"]) return 1;
    if ([l isEqualToString:@"pl"]) return 2;
    if ([l isEqualToString:@"ru"]) return 3;
    return 0;
}

- (NSString *)languageForSegmentIndex:(NSInteger)idx {
    switch (idx) {
        case 1: return @"en";
        case 2: return @"pl";
        case 3: return @"ru";
        default: return @"auto";
    }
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
    self.controlsBar.backgroundColor = theme.libraryCardColor;
    self.langSegment.tintColor = theme.accentColor;
    self.searchBar.tintColor = theme.accentColor;
    self.searchBar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
    k93_applyKeyboardAppearanceToSearchBar(self.searchBar, theme.isDark);

    self.tableView.backgroundColor = theme.libraryBackgroundColor;
    self.tableView.separatorColor = theme.borderColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = theme.libraryCardColor;
        bar.tintColor = theme.accentColor;
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: theme.textColor};
    }

    self.headerCard.backgroundColor = theme.libraryCardColor;
    self.wordLabel.textColor = theme.textColor;
    self.phoneticLabel.textColor = theme.accentColor;
    self.metaLabel.textColor = theme.secondaryTextColor;

    self.spinner.activityIndicatorViewStyle = theme.isDark ? UIActivityIndicatorViewStyleWhite : UIActivityIndicatorViewStyleGray;
    self.stateTitleLabel.textColor = theme.textColor;
    self.stateDetailLabel.textColor = theme.secondaryTextColor;
    self.retryButton.backgroundColor = theme.accentColor;
    [self.retryButton setTitleColor:theme.onAccentButtonColor forState:UIControlStateNormal];
    self.freeDictsButton.backgroundColor = theme.libraryCardColor;
    self.freeDictsButton.layer.borderColor = theme.accentColor.CGColor;
    [self.freeDictsButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
    self.downloadBanner.backgroundColor = theme.libraryCardColor;
    self.downloadBanner.layer.borderColor = theme.borderColor.CGColor;
    self.downloadBannerLabel.textColor = theme.accentColor;

    [self.tableView reloadData];
}

#pragma mark - Actions

- (void)dismissSelf {
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)languageSegmentChanged:(UISegmentedControl *)sender {
    self.selectedLanguage = [self languageForSegmentIndex:sender.selectedSegmentIndex];
    NSString *word = [self.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (word.length > 0) {
        [self performLookupForWord:word];
    }
}

- (void)retryTapped {
    NSString *word = [self.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (word.length > 0) {
        [self performLookupForWord:word];
    }
}

- (void)promptClearCache {
    NSInteger count = [[K93DictionaryService sharedService] cachedEntryCount];
    NSString *msg = [NSString stringWithFormat:@"Remove %ld cached offline dictionary entries?", (long)count];
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    __weak typeof(self) weakSelf = self;
    [K93ThemedAlertController presentConfirmFrom:self
                                           title:@"Clear Dictionary Cache"
                                         message:msg
                                    confirmTitle:@"Clear"
                                     destructive:YES
                                     cancelTitle:@"Cancel"
                                           theme:theme
                                       onConfirm:^{
        [[K93DictionaryService sharedService] clearCache];
        [weakSelf updateUIState];
    }];
}

- (void)presentWikDictBrowser {
    [self.searchBar resignFirstResponder];
    K93WikDictBrowserViewController *browser = [[K93WikDictBrowserViewController alloc] initWithThemeMode:self.themeMode];
    __weak typeof(self) weakSelf = self;
    browser.onDictionaryInstalled = ^(NSString * _Nullable basename) {
        (void)basename;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s updateUIState];
        NSString *word = [s.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (word.length > 0) {
            [s performLookupForWord:word];
        }
    };
    if (self.navigationController) {
        [self.navigationController pushViewController:browser animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:browser];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        [self presentViewController:nav animated:YES completion:nil];
    }
}

- (void)performLookupForWord:(NSString *)word {
    [self.searchBar resignFirstResponder];
    self.lookupGeneration++;
    NSUInteger myGen = self.lookupGeneration;
    self.isLoading = YES;
    self.errorMessage = nil;
    self.currentEntry = nil;
    [self updateUIState];

    __weak typeof(self) weakSelf = self;
    [[K93DictionaryService sharedService] lookupWord:word
                                            language:self.selectedLanguage
                                          completion:^(K93DictionaryEntry * _Nullable entry, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.lookupGeneration != myGen) return;
        strongSelf.isLoading = NO;
        if (error || !entry) {
            strongSelf.currentEntry = nil;
            strongSelf.errorMessage = error.localizedDescription ?: @"Word lookup failed.";
        } else {
            strongSelf.currentEntry = entry;
            strongSelf.errorMessage = nil;
        }
        [strongSelf updateUIState];
    }];
}

- (void)updateUIState {
    if (self.isLoading) {
        self.tableView.tableHeaderView = nil;
        self.stateView.hidden = NO;
        [self.spinner startAnimating];
        self.stateTitleLabel.text = @"Looking Up Word...";
        self.stateDetailLabel.text = self.searchBar.text ?: @"";
        self.retryButton.hidden = YES;
        self.freeDictsButton.hidden = YES;
        [self.tableView reloadData];
        return;
    }

    [self.spinner stopAnimating];

    if (self.currentEntry) {
        self.stateView.hidden = YES;
        self.wordLabel.text = self.currentEntry.word;
        self.phoneticLabel.text = self.currentEntry.phonetic.length > 0 ? self.currentEntry.phonetic : @" ";
        if (self.currentEntry.fromOfflineDict) {
            NSString *bookName = self.currentEntry.offlineBookName.length > 0
                ? self.currentEntry.offlineBookName
                : (self.currentEntry.source.length > 0 ? self.currentEntry.source : @"StarDict");
            self.statusBadgeLabel.text = [NSString stringWithFormat:@"Offline: %@", bookName];
            self.statusBadgeLabel.backgroundColor = [UIColor colorWithRed:0.12 green:0.50 blue:0.42 alpha:1.0];
        } else if (self.currentEntry.fromCache) {
            self.statusBadgeLabel.text = @"OFFLINE CACHE";
            self.statusBadgeLabel.backgroundColor = [UIColor colorWithRed:0.13 green:0.56 blue:0.40 alpha:1.0];
        } else {
            self.statusBadgeLabel.text = @"ONLINE";
            self.statusBadgeLabel.backgroundColor = [UIColor colorWithRed:0.18 green:0.46 blue:0.78 alpha:1.0];
        }
        self.metaLabel.text = [NSString stringWithFormat:@"Language: %@ | Source: %@",
                               (self.currentEntry.language.uppercaseString ?: @"EN"),
                               (self.currentEntry.source.length > 0 ? self.currentEntry.source : @"dictionary")];
        self.tableView.tableHeaderView = self.headerCard;
        [self layoutHeaderCard];
        [self.tableView reloadData];
        return;
    }

    self.tableView.tableHeaderView = nil;
    self.stateView.hidden = NO;

    if (self.errorMessage.length > 0) {
        self.stateTitleLabel.text = @"Lookup Unavailable";
        self.stateDetailLabel.text = self.errorMessage;
        self.retryButton.hidden = NO;
        self.freeDictsButton.hidden = NO;
    } else {
        NSInteger cachedCount = [[K93DictionaryService sharedService] cachedEntryCount];
        NSUInteger starDictCount = [[K93StarDictManager sharedManager] readyDictionaryCount];
        self.stateTitleLabel.text = @"Dictionary Lookup";
        if (starDictCount > 0) {
            self.stateDetailLabel.text = [NSString stringWithFormat:
                @"Search English, Polish, or Russian words. Offline StarDicts: %lu | Cached words: %ld.",
                (unsigned long)starDictCount, (long)cachedCount];
        } else {
            self.stateDetailLabel.text = [NSString stringWithFormat:
                @"Search English, Polish, or Russian words. Cached offline words: %ld.",
                (long)cachedCount];
        }
        self.retryButton.hidden = YES;
        self.freeDictsButton.hidden = NO;
    }
    [self layoutStateView];
    [self.tableView reloadData];
}

#pragma mark - UISearchBarDelegate

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    NSString *word = [searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (word.length > 0) {
        [self performLookupForWord:word];
    }
}

#pragma mark - UITableViewDataSource & Delegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)self.currentEntry.meanings.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if ((NSUInteger)section >= self.currentEntry.meanings.count) return 0;
    K93DictionaryMeaning *m = self.currentEntry.meanings[(NSUInteger)section];
    return (NSInteger)(m.definitions.count + m.examples.count);
}

- (nullable NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if ((NSUInteger)section >= self.currentEntry.meanings.count) return nil;
    K93DictionaryMeaning *m = self.currentEntry.meanings[(NSUInteger)section];
    return m.partOfSpeech.length > 0 ? m.partOfSpeech.uppercaseString : @"DEFINITION";
}

- (NSString *)displayTextForIndexPath:(NSIndexPath *)indexPath isExample:(BOOL *)outIsExample {
    K93DictionaryMeaning *m = self.currentEntry.meanings[(NSUInteger)indexPath.section];
    NSUInteger row = (NSUInteger)indexPath.row;
    if (row < m.definitions.count) {
        if (outIsExample) *outIsExample = NO;
        return [NSString stringWithFormat:@"%lu. %@", (unsigned long)(row + 1), m.definitions[row]];
    }
    NSUInteger exIdx = row - m.definitions.count;
    if (outIsExample) *outIsExample = YES;
    if (exIdx < m.examples.count) {
        return [NSString stringWithFormat:@"Example: \"%@\"", m.examples[exIdx]];
    }
    return @"";
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    BOOL isEx = NO;
    NSString *text = [self displayTextForIndexPath:indexPath isExample:&isEx];
    UIFont *font = isEx ? [UIFont italicSystemFontOfSize:13.5] : [UIFont systemFontOfSize:15.0];
    CGFloat maxW = MAX(180.0, CGRectGetWidth(tableView.bounds) - 32.0);
    CGRect rect = [text boundingRectWithSize:CGSizeMake(maxW, CGFLOAT_MAX)
                                     options:(NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading)
                                  attributes:@{NSFontAttributeName: font}
                                     context:nil];
    return MAX(44.0, ceil(rect.size.height) + 22.0);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"K93DictCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"K93DictCell"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.numberOfLines = 0;
    }
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    cell.backgroundColor = theme.libraryCardColor;
    cell.contentView.backgroundColor = theme.libraryCardColor;

    BOOL isEx = NO;
    cell.textLabel.text = [self displayTextForIndexPath:indexPath isExample:&isEx];
    if (isEx) {
        cell.textLabel.font = [UIFont italicSystemFontOfSize:13.5];
        cell.textLabel.textColor = theme.secondaryTextColor;
    } else {
        cell.textLabel.font = [UIFont systemFontOfSize:15.0];
        cell.textLabel.textColor = theme.textColor;
    }
    return cell;
}

@end
