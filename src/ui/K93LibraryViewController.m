#import "K93LibraryViewController.h"
#import "K93LibraryManager.h"
#import "K93Theme.h"
#import "K93PDFReaderViewController.h"
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
#import "K93DjVuReaderViewController.h"
#endif
#import "K93TextReaderViewController.h"
#import "K93CBZReaderViewController.h"
#import "K93WiFiServer.h"
#import "K93OPDSViewController.h"
#import "K93KoSyncClient.h"
#import "K93HTTPClient.h"

static UIColor *k93_badgeColorForFormat(K93BookFormat format) {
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
        default:                return [UIColor darkGrayColor];
    }
}

static NSString *k93_formatFileSize(int64_t bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
}

#pragma mark - Grid Card Cell

@interface K93BookGridCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *fallbackCoverTitle;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, copy) NSString *representedPath;
@end

@implementation K93BookGridCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.contentView.backgroundColor = [UIColor whiteColor];
        self.contentView.layer.cornerRadius = 8.0;
        self.contentView.layer.borderWidth = 0.75;
        self.contentView.layer.borderColor = [UIColor colorWithWhite:0.84 alpha:1.0].CGColor;
        self.contentView.clipsToBounds = YES;

        _coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES;
        _coverView.backgroundColor = [UIColor colorWithRed:0.93 green:0.91 blue:0.87 alpha:1.0];
        [self.contentView addSubview:_coverView];

        _fallbackCoverTitle = [[UILabel alloc] initWithFrame:CGRectZero];
        _fallbackCoverTitle.font = [UIFont fontWithName:@"Georgia-Bold" size:13.0] ?: [UIFont boldSystemFontOfSize:13.0];
        _fallbackCoverTitle.textColor = [UIColor colorWithWhite:0.25 alpha:1.0];
        _fallbackCoverTitle.textAlignment = NSTextAlignmentCenter;
        _fallbackCoverTitle.numberOfLines = 4;
        [self.contentView addSubview:_fallbackCoverTitle];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont boldSystemFontOfSize:10.0];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.layer.cornerRadius = 4.0;
        _formatPill.clipsToBounds = YES;
        [self.contentView addSubview:_formatPill];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
        _titleLabel.textColor = [UIColor colorWithWhite:0.12 alpha:1.0];
        _titleLabel.numberOfLines = 2;
        [self.contentView addSubview:_titleLabel];

        _authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _authorLabel.font = [UIFont systemFontOfSize:11.0];
        _authorLabel.textColor = [UIColor colorWithWhite:0.45 alpha:1.0];
        _authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_authorLabel];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.backgroundColor = [UIColor colorWithWhite:0.88 alpha:1.0];
        _progressTrack.layer.cornerRadius = 2.0;
        [self.contentView addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.backgroundColor = [UIColor colorWithRed:0.16 green:0.42 blue:0.78 alpha:1.0];
        _progressFill.layer.cornerRadius = 2.0;
        [_progressTrack addSubview:_progressFill];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);
    CGFloat coverH = floor(h * 0.68);

    self.coverView.frame = CGRectMake(0.0, 0.0, w, coverH);
    self.fallbackCoverTitle.frame = CGRectInset(self.coverView.frame, 10.0, 14.0);
    self.formatPill.frame = CGRectMake(w - 52.0, 8.0, 44.0, 18.0);

    CGFloat pad = 8.0;
    self.titleLabel.frame = CGRectMake(pad, coverH + 5.0, w - pad * 2.0, 32.0);
    self.authorLabel.frame = CGRectMake(pad, coverH + 38.0, w - pad * 2.0, 15.0);

    CGFloat barY = h - 10.0;
    CGFloat barW = w - pad * 2.0;
    self.progressTrack.frame = CGRectMake(pad, barY, barW, 4.0);
    CGFloat clamped = (CGFloat)MAX(0.0, MIN(1.0, self.progressValue));
    self.progressFill.frame = CGRectMake(0.0, 0.0, barW * clamped, 4.0);
}

@end

#pragma mark - List Row Cell

@interface K93BookListCell : UITableViewCell
@property (nonatomic, strong) UIImageView *thumbView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, copy) NSString *representedPath;
@end

@implementation K93BookListCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _thumbView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _thumbView.contentMode = UIViewContentModeScaleAspectFill;
        _thumbView.clipsToBounds = YES;
        _thumbView.layer.cornerRadius = 4.0;
        _thumbView.backgroundColor = [UIColor colorWithRed:0.93 green:0.91 blue:0.87 alpha:1.0];
        [self.contentView addSubview:_thumbView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont systemFontOfSize:13.0];
        _subtitleLabel.textColor = [UIColor grayColor];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_subtitleLabel];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont boldSystemFontOfSize:10.0];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.layer.cornerRadius = 4.0;
        _formatPill.clipsToBounds = YES;
        [self.contentView addSubview:_formatPill];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.backgroundColor = [UIColor colorWithWhite:0.88 alpha:1.0];
        _progressTrack.layer.cornerRadius = 2.0;
        [self.contentView addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.backgroundColor = [UIColor colorWithRed:0.16 green:0.42 blue:0.78 alpha:1.0];
        _progressFill.layer.cornerRadius = 2.0;
        [_progressTrack addSubview:_progressFill];

        _progressLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _progressLabel.font = [UIFont systemFontOfSize:11.0];
        _progressLabel.textColor = [UIColor grayColor];
        _progressLabel.textAlignment = NSTextAlignmentRight;
        [self.contentView addSubview:_progressLabel];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);

    self.thumbView.frame = CGRectMake(14.0, 8.0, 44.0, h - 16.0);
    CGFloat textX = 70.0;
    CGFloat rightEdge = w - 16.0;

    self.formatPill.frame = CGRectMake(rightEdge - 46.0, 12.0, 46.0, 18.0);
    self.progressLabel.frame = CGRectMake(rightEdge - 46.0, h - 22.0, 46.0, 14.0);

    CGFloat titleW = MAX(80.0, rightEdge - textX - 56.0);
    self.titleLabel.frame = CGRectMake(textX, 10.0, titleW, 20.0);
    self.subtitleLabel.frame = CGRectMake(textX, 32.0, titleW, 17.0);

    CGFloat barW = MAX(80.0, rightEdge - textX - 54.0);
    self.progressTrack.frame = CGRectMake(textX, h - 16.0, barW, 4.0);
    CGFloat clamped = (CGFloat)MAX(0.0, MIN(1.0, self.progressValue));
    self.progressFill.frame = CGRectMake(0.0, 0.0, barW * clamped, 4.0);
}

@end

#pragma mark - K93LibraryViewController

@interface K93LibraryViewController () <UICollectionViewDataSource, UICollectionViewDelegate,
                                        UICollectionViewDelegateFlowLayout, UITableViewDataSource,
                                        UITableViewDelegate, UISearchBarDelegate>
@property (nonatomic, strong) NSArray<K93Book *> *books;
@property (nonatomic, assign) K93SortOrder sortOrder;
@property (nonatomic, copy) NSString *searchQuery;
@property (nonatomic, assign) BOOL isGridMode;

@property (nonatomic, strong) UIView *controlsBar;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UISegmentedControl *sortControl;
@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *emptyLabel;

@property (nonatomic, strong) UIBarButtonItem *layoutToggleItem;
@property (nonatomic, strong) UIBarButtonItem *wifiItem;
@property (nonatomic, strong, nullable) K93WiFiServer *wifiServer;
@property (nonatomic, strong) dispatch_queue_t coverQueue;
@end

@implementation K93LibraryViewController

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _books = @[];
        _sortOrder = K93SortOrderRecent;
        _searchQuery = @"";
        _isGridMode = YES;
        _coverQueue = dispatch_queue_create("org.olekkut.k93reader.ui.covers", DISPATCH_QUEUE_CONCURRENT);
        self.title = @"K93Reader";
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.wifiServer stop];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.96 green:0.95 blue:0.93 alpha:1.0];

    /* Navigation bar controls: Grid/List, Wi-Fi Transfer, OPDS, Sync */
    self.layoutToggleItem = [[UIBarButtonItem alloc] initWithTitle:@"List"
                                                             style:UIBarButtonItemStylePlain
                                                            target:self
                                                            action:@selector(toggleLayoutMode)];
    UIBarButtonItem *rescanItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                      target:self
                                                      action:@selector(reloadLibraryFromDisk)];
    self.navigationItem.leftBarButtonItems = @[self.layoutToggleItem, rescanItem];

    self.wifiItem = [[UIBarButtonItem alloc] initWithTitle:@"Wi-Fi"
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(toggleWiFiTransfer)];
    UIBarButtonItem *opdsItem = [[UIBarButtonItem alloc] initWithTitle:@"OPDS"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(openOPDSCatalogs)];
    UIBarButtonItem *syncItem = [[UIBarButtonItem alloc] initWithTitle:@"Sync"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(openKoSyncSettings)];
    self.navigationItem.rightBarButtonItems = @[self.wifiItem, opdsItem, syncItem];

    /* Search + Sort controls strip */
    self.controlsBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.controlsBar.backgroundColor = [UIColor colorWithRed:0.94 green:0.93 blue:0.90 alpha:1.0];
    [self.view addSubview:self.controlsBar];

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    self.searchBar.placeholder = @"Search title, author, filename...";
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.delegate = self;
    [self.controlsBar addSubview:self.searchBar];

    self.sortControl = [[UISegmentedControl alloc] initWithItems:@[@"Recent", @"Title", @"Author", @"Format"]];
    self.sortControl.selectedSegmentIndex = 0;
    [self.sortControl addTarget:self action:@selector(sortChanged:) forControlEvents:UIControlEventValueChanged];
    [self.controlsBar addSubview:self.sortControl];

    /* Grid View (UICollectionView) */
    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.minimumInteritemSpacing = 14.0;
    flow.minimumLineSpacing = 18.0;
    flow.sectionInset = UIEdgeInsetsMake(16.0, 16.0, 20.0, 16.0);

    self.collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    self.collectionView.backgroundColor = [UIColor clearColor];
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    [self.collectionView registerClass:[K93BookGridCell class] forCellWithReuseIdentifier:@"BookGridCell"];
    UILongPressGestureRecognizer *lp =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleGridLongPress:)];
    [self.collectionView addGestureRecognizer:lp];
    [self.view addSubview:self.collectionView];

    /* List View (UITableView) */
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 76.0;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    self.tableView.hidden = YES;
    [self.tableView registerClass:[K93BookListCell class] forCellReuseIdentifier:@"BookListCell"];
    [self.view addSubview:self.tableView];

    /* Empty state label */
    self.emptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.emptyLabel.text = @"No books found.\nTap Wi-Fi or OPDS above to transfer EPUB, PDF, DjVu, FB2, MOBI, RTF, HTML, DOCX, CBZ, MD, or TXT books.";
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.font = [UIFont systemFontOfSize:16.0];
    self.emptyLabel.textColor = [UIColor grayColor];
    self.emptyLabel.hidden = YES;
    [self.view addSubview:self.emptyLabel];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleLibraryChangedNotification:)
                                                 name:K93LibraryDidChangeNotification
                                               object:nil];

    [self reloadLibraryFromDisk];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    [self reloadBooksFromDatabase];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat h = CGRectGetHeight(self.view.bounds);
    CGFloat topY = self.topLayoutGuide.length;

    BOOL wide = (w >= 680.0);
    CGFloat barH = wide ? 52.0 : 92.0;
    self.controlsBar.frame = CGRectMake(0.0, topY, w, barH);

    if (wide) {
        CGFloat sortW = 300.0;
        self.searchBar.frame = CGRectMake(8.0, 4.0, w - sortW - 28.0, 44.0);
        self.sortControl.frame = CGRectMake(w - sortW - 14.0, 11.0, sortW, 30.0);
    } else {
        self.searchBar.frame = CGRectMake(8.0, 2.0, w - 16.0, 44.0);
        self.sortControl.frame = CGRectMake(14.0, 52.0, w - 28.0, 30.0);
    }

    CGRect bodyFrame = CGRectMake(0.0, topY + barH, w, MAX(0.0, h - topY - barH));
    self.collectionView.frame = bodyFrame;
    self.tableView.frame = bodyFrame;
    self.emptyLabel.frame = CGRectInset(bodyFrame, 40.0, 40.0);
    [self.collectionView.collectionViewLayout invalidateLayout];
}

#pragma mark - Data Loading

- (void)reloadLibraryFromDisk {
    __weak typeof(self) weakSelf = self;
    [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:^(NSArray<K93Book *> *books) {
        (void)books;
        [weakSelf reloadBooksFromDatabase];
    }];
}

- (void)reloadBooksFromDatabase {
    self.books = [[K93LibraryManager sharedManager] booksSortedBy:self.sortOrder
                                                      searchQuery:self.searchQuery] ?: @[];
    self.emptyLabel.hidden = (self.books.count > 0);
    [self.collectionView reloadData];
    [self.tableView reloadData];
}

- (void)handleLibraryChangedNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadBooksFromDatabase];
    });
}

#pragma mark - Actions

- (void)toggleLayoutMode {
    self.isGridMode = !self.isGridMode;
    self.collectionView.hidden = !self.isGridMode;
    self.tableView.hidden = self.isGridMode;
    self.layoutToggleItem.title = self.isGridMode ? @"List" : @"Grid";
    if (self.isGridMode) {
        [self.collectionView reloadData];
    } else {
        [self.tableView reloadData];
    }
}

- (void)sortChanged:(UISegmentedControl *)sender {
    self.sortOrder = (K93SortOrder)sender.selectedSegmentIndex;
    [self reloadBooksFromDatabase];
}

- (void)openBook:(K93Book *)book {
    if (!book) return;
    [self.searchBar resignFirstResponder];

    UIViewController *readerVC = nil;
    if (book.format == K93BookFormatPDF) {
        readerVC = [[K93PDFReaderViewController alloc] initWithBook:book];
    } else if (book.format == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
        readerVC = [[K93DjVuReaderViewController alloc] initWithBook:book];
#else
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"DjVu Unavailable"
                                                message:@"This build was compiled without libdjvulibre."
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
#endif
    } else if (book.format == K93BookFormatCBZ) {
        readerVC = [[K93CBZReaderViewController alloc] initWithBook:book];
    } else {
        readerVC = [[K93TextReaderViewController alloc] initWithBook:book];
    }
    [self.navigationController pushViewController:readerVC animated:YES];
}

- (void)showBookInfoSheetForBook:(K93Book *)book sourceRect:(CGRect)sourceRect sourceView:(UIView *)sourceView {
    NSString *fmt = K93BookFormatBadgeTitle(book.format);
    NSString *msg = [NSString stringWithFormat:@"Author: %@\nFormat: %@ · Size: %@\nProgress: %.0f%%\nFile: %@",
                     (book.author.length > 0 ? book.author : @"Unknown"),
                     fmt,
                     k93_formatFileSize(book.fileSize),
                     book.progress * 100.0,
                     book.fileName ?: @""];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:(book.title.length > 0 ? book.title : book.fileName)
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Open Book" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf openBook:book];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Delete Book" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        NSError *err = nil;
        [[K93LibraryManager sharedManager] deleteBook:book error:&err];
        [weakSelf reloadBooksFromDatabase];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = sourceView;
    sheet.popoverPresentationController.sourceRect = sourceRect;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)handleGridLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [gr locationInView:self.collectionView];
    NSIndexPath *ip = [self.collectionView indexPathForItemAtPoint:pt];
    if (!ip || (NSUInteger)ip.item >= self.books.count) return;
    UICollectionViewCell *cell = [self.collectionView cellForItemAtIndexPath:ip];
    [self showBookInfoSheetForBook:self.books[(NSUInteger)ip.item]
                        sourceRect:(cell ? cell.bounds : CGRectMake(pt.x, pt.y, 1, 1))
                        sourceView:(cell ?: self.collectionView)];
}

- (void)toggleWiFiTransfer {
    if (self.wifiServer && self.wifiServer.isRunning) {
        NSString *urlStr = [self.wifiServer serverURLString];
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"Wi-Fi Transfer Running"
                                                message:[NSString stringWithFormat:@"Open in any browser on your LAN:\n\n%@\n\nUploads stream straight to /var/mobile/Documents/K93Reader/.", urlStr]
                                         preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:@"Keep Running" style:UIAlertActionStyleDefault handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Stop Server" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            (void)a;
            [weakSelf.wifiServer stop];
            weakSelf.wifiServer = nil;
            weakSelf.wifiItem.title = @"Wi-Fi";
        }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }

    NSString *rootDir = [K93LibraryManager sharedManager].rootDirectory;
    K93WiFiServer *srv = [[K93WiFiServer alloc] initWithRootDirectory:rootDir];
    __weak typeof(self) weakSelf = self;
    srv.onBooksChanged = ^(NSString * _Nullable affectedPath) {
        if (affectedPath.length > 0) {
            [[K93LibraryManager sharedManager] refreshBookAtPath:affectedPath];
        } else {
            [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:nil];
        }
        [weakSelf reloadBooksFromDatabase];
    };

    NSError *err = nil;
    if (![srv startOnPort:8080 error:&err]) {
        UIAlertController *fail =
            [UIAlertController alertControllerWithTitle:@"Wi-Fi Server Error"
                                                message:err.localizedDescription ?: @"Unable to bind port 8080"
                                         preferredStyle:UIAlertControllerStyleAlert];
        [fail addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:fail animated:YES completion:nil];
        return;
    }

    self.wifiServer = srv;
    self.wifiItem.title = @"Wi-Fi ON";

    NSString *urlStr = [srv serverURLString];
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Wi-Fi Book Transfer Active"
                                            message:[NSString stringWithFormat:@"Open this address in a browser on your computer or phone:\n\n%@", urlStr]
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK (Keep Running)" style:UIAlertActionStyleDefault handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Stop Server" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf.wifiServer stop];
        weakSelf.wifiServer = nil;
        weakSelf.wifiItem.title = @"Wi-Fi";
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)openOPDSCatalogs {
    K93OPDSViewController *opds = [[K93OPDSViewController alloc] initWithCatalogList];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:opds];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openKoSyncSettings {
    K93KoSyncClient *sync = [K93KoSyncClient sharedClient];
    NSString *tlsInfo = [K93HTTPClient tlsBackendDescription];
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"KOReader Sync (kosync)"
                                            message:[NSString stringWithFormat:@"TLS: %@\nEnter your kosync server URL, username, and password.", tlsInfo]
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"https://sync.koreader.rocks";
        tf.text = sync.serverURL;
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Username";
        tf.text = sync.username;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = sync.passwordMD5.length > 0 ? @"Password (unchanged if blank)" : @"Password";
        tf.secureTextEntry = YES;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [sync configureServerURL:alert.textFields[0].text
                        username:alert.textFields[1].text
                   plainPassword:alert.textFields[2].text];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UISearchBarDelegate

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    (void)searchBar;
    self.searchQuery = searchText ?: @"";
    [self reloadBooksFromDatabase];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

#pragma mark - UICollectionViewDataSource & Delegate (Grid)

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)collectionView;
    (void)section;
    return (NSInteger)self.books.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    K93BookGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"BookGridCell"
                                                                      forIndexPath:indexPath];
    K93Book *book = self.books[(NSUInteger)indexPath.item];
    cell.representedPath = book.filePath;
    cell.titleLabel.text = book.title.length > 0 ? book.title : book.fileName;
    cell.authorLabel.text = book.author.length > 0 ? book.author : k93_formatFileSize(book.fileSize);
    cell.formatPill.text = K93BookFormatBadgeTitle(book.format);
    cell.formatPill.backgroundColor = k93_badgeColorForFormat(book.format);
    cell.progressValue = book.progress;
    cell.coverView.image = nil;
    cell.fallbackCoverTitle.text = cell.titleLabel.text;
    cell.fallbackCoverTitle.hidden = NO;
    [cell setNeedsLayout];

    NSString *targetPath = book.filePath;
    dispatch_async(self.coverQueue, ^{
        UIImage *img = [[K93LibraryManager sharedManager] coverImageForBook:book
                                                                 targetSize:CGSizeMake(180.0, 240.0)];
        if (img) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([cell.representedPath isEqualToString:targetPath]) {
                    cell.coverView.image = img;
                    cell.fallbackCoverTitle.hidden = YES;
                }
            });
        }
    });

    return cell;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)collectionViewLayout;
    (void)indexPath;
    CGFloat w = CGRectGetWidth(collectionView.bounds);
    NSInteger cols = (w >= 900.0) ? 5 : ((w >= 680.0) ? 4 : ((w >= 460.0) ? 3 : 2));
    CGFloat pad = 16.0 * 2.0 + 14.0 * (cols - 1);
    CGFloat cellW = floor((w - pad) / (CGFloat)cols);
    CGFloat cellH = floor(cellW * 1.48);
    return CGSizeMake(MAX(120.0, cellW), MAX(190.0, cellH));
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)collectionView;
    if ((NSUInteger)indexPath.item < self.books.count) {
        [self openBook:self.books[(NSUInteger)indexPath.item]];
    }
}

#pragma mark - UITableViewDataSource & Delegate (List)

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.books.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93BookListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"BookListCell"
                                                            forIndexPath:indexPath];
    K93Book *book = self.books[(NSUInteger)indexPath.row];
    cell.representedPath = book.filePath;
    cell.titleLabel.text = book.title.length > 0 ? book.title : book.fileName;
    cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ · %@",
                               (book.author.length > 0 ? book.author : @"Unknown Author"),
                               k93_formatFileSize(book.fileSize)];
    cell.formatPill.text = K93BookFormatBadgeTitle(book.format);
    cell.formatPill.backgroundColor = k93_badgeColorForFormat(book.format);
    cell.progressValue = book.progress;
    cell.progressLabel.text = [NSString stringWithFormat:@"%.0f%%", book.progress * 100.0];
    cell.thumbView.image = nil;
    [cell setNeedsLayout];

    NSString *targetPath = book.filePath;
    dispatch_async(self.coverQueue, ^{
        UIImage *img = [[K93LibraryManager sharedManager] coverImageForBook:book
                                                                 targetSize:CGSizeMake(88.0, 120.0)];
        if (img) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([cell.representedPath isEqualToString:targetPath]) {
                    cell.thumbView.image = img;
                }
            });
        }
    });

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row < self.books.count) {
        [self openBook:self.books[(NSUInteger)indexPath.row]];
    }
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    return YES;
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (editingStyle == UITableViewCellEditingStyleDelete && (NSUInteger)indexPath.row < self.books.count) {
        K93Book *book = self.books[(NSUInteger)indexPath.row];
        [[K93LibraryManager sharedManager] deleteBook:book error:nil];
        [self reloadBooksFromDatabase];
    }
}

@end
