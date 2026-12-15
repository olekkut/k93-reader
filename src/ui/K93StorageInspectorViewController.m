#import "K93StorageInspectorViewController.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93BookCoverGenerator.h"
#import "K93AudioPlayerViewController.h"
#import "K93ModalDismissHelper.h"

#import <math.h>

typedef NS_ENUM(NSInteger, K93StorageSortMode) {
    K93StorageSortModeFileSize  = 0,
    K93StorageSortModeCacheSize = 1,
    K93StorageSortModeTitle     = 2,
    K93StorageSortModeFormat    = 3
};

static NSString *k93_storageFormatBytes(int64_t bytes) {
    if (bytes <= 0) return @"0 B";
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    if (bytes < 1024LL * 1024LL * 1024LL) {
        return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
    }
    return [NSString stringWithFormat:@"%.2f GB", (double)bytes / (1024.0 * 1024.0 * 1024.0)];
}

static int64_t k93_directorySizeBytes(NSString *dirPath) {
    if (dirPath.length == 0) return 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:dirPath isDirectory:&isDir] || !isDir) {
        return 0;
    }
    int64_t total = 0;
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:dirPath];
    NSString *rel = nil;
    while ((rel = [en nextObject]) != nil) {
        NSString *full = [dirPath stringByAppendingPathComponent:rel];
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
        if ([attrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
            total += [attrs[NSFileSize] longLongValue];
        }
    }
    return total;
}

static int64_t k93_fileSizeBytes(NSString *path) {
    if (path.length == 0) return 0;
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    return [attrs[NSFileSize] longLongValue];
}

@interface K93StorageCategoryItem : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) UIColor *color;
@property (nonatomic, assign) int64_t bytes;
@end

@implementation K93StorageCategoryItem
@end

@interface K93StorageBookRow : NSObject
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *formatBadge;
@property (nonatomic, assign) int64_t fileSize;
@property (nonatomic, assign) int64_t cacheSize;
@end

@implementation K93StorageBookRow
@end

#pragma mark - Flat Segmented Disk Usage Bar (Zero Shadows, CoreGraphics)

@interface K93StorageSegmentedBarView : UIView
@property (nonatomic, copy) NSArray<K93StorageCategoryItem *> *categories;
@property (nonatomic, strong) UIColor *trackColor;
@property (nonatomic, strong) UIColor *borderColor;
@end

@implementation K93StorageSegmentedBarView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        self.contentMode = UIViewContentModeRedraw;
    }
    return self;
}

- (void)setCategories:(NSArray<K93StorageCategoryItem *> *)categories {
    _categories = [categories copy];
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    UIColor *bg = self.trackColor ?: [UIColor colorWithWhite:0.90 alpha:1.0];
    [bg setFill];
    CGContextFillRect(ctx, rect);

    int64_t total = 0;
    NSInteger nonZeroCount = 0;
    for (K93StorageCategoryItem *cat in self.categories) {
        if (cat.bytes > 0) {
            total += cat.bytes;
            nonZeroCount++;
        }
    }

    CGFloat w = CGRectGetWidth(rect);
    CGFloat h = CGRectGetHeight(rect);
    if (total > 0 && w > 4.0) {
        CGFloat minSeg = 4.0;
        CGFloat usableW = w;
        CGFloat x = 0.0;
        NSInteger drawn = 0;
        for (K93StorageCategoryItem *cat in self.categories) {
            if (cat.bytes <= 0) continue;
            drawn++;
            CGFloat frac = (CGFloat)((double)cat.bytes / (double)total);
            CGFloat segW = floor(frac * usableW);
            if (segW < minSeg) segW = minSeg;
            if (drawn == nonZeroCount || x + segW > w) {
                segW = MAX(0.0, w - x);
            }
            if (segW > 0.0) {
                [cat.color setFill];
                CGContextFillRect(ctx, CGRectMake(x, 0.0, segW, h));
                x += segW;
            }
        }
    }

    CGFloat lineW = 1.0 / [UIScreen mainScreen].scale;
    [(self.borderColor ?: [UIColor colorWithWhite:0.75 alpha:1.0]) setStroke];
    CGContextSetLineWidth(ctx, lineW);
    CGContextStrokeRect(ctx, CGRectInset(rect, lineW * 0.5, lineW * 0.5));
}

@end

#pragma mark - Compact Tabular Book Storage Row Cell

@interface K93StorageBookCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UILabel *fileSizeLabel;
@property (nonatomic, strong) UILabel *cacheSizeLabel;
- (void)applyTheme:(K93Theme *)theme;
@end

@implementation K93StorageBookCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.opaque = YES;
        self.contentView.opaque = YES;

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        [self.contentView addSubview:_titleLabel];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont boldSystemFontOfSize:9.5];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.opaque = YES;
        [self.contentView addSubview:_formatPill];

        _fileSizeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _fileSizeLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:12.0] ?: [UIFont systemFontOfSize:12.0];
        _fileSizeLabel.textAlignment = NSTextAlignmentRight;
        _fileSizeLabel.opaque = YES;
        [self.contentView addSubview:_fileSizeLabel];

        _cacheSizeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _cacheSizeLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:12.0] ?: [UIFont systemFontOfSize:12.0];
        _cacheSizeLabel.textAlignment = NSTextAlignmentRight;
        _cacheSizeLabel.opaque = YES;
        [self.contentView addSubview:_cacheSizeLabel];
    }
    return self;
}

- (void)applyTheme:(K93Theme *)theme {
    UIColor *bg = theme.libraryCardColor;
    self.backgroundColor = bg;
    self.contentView.backgroundColor = bg;
    self.titleLabel.backgroundColor = bg;
    self.titleLabel.textColor = theme.textColor;
    self.fileSizeLabel.backgroundColor = bg;
    self.fileSizeLabel.textColor = theme.textColor;
    self.cacheSizeLabel.backgroundColor = bg;
    self.cacheSizeLabel.textColor = theme.secondaryTextColor;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);

    CGFloat pad = 14.0;
    CGFloat cacheW = 76.0;
    CGFloat fileW = 82.0;
    CGFloat fmtW = 46.0;

    CGFloat cacheX = w - pad - cacheW;
    CGFloat fileX = cacheX - 8.0 - fileW;
    CGFloat fmtX = fileX - 10.0 - fmtW;
    CGFloat titleW = MAX(80.0, fmtX - pad - 10.0);

    self.titleLabel.frame = CGRectMake(pad, floor((h - 20.0) * 0.5), titleW, 20.0);
    self.formatPill.frame = CGRectMake(fmtX, floor((h - 18.0) * 0.5), fmtW, 18.0);
    self.fileSizeLabel.frame = CGRectMake(fileX, floor((h - 18.0) * 0.5), fileW, 18.0);
    self.cacheSizeLabel.frame = CGRectMake(cacheX, floor((h - 18.0) * 0.5), cacheW, 18.0);
}

@end

#pragma mark - K93StorageInspectorViewController

@interface K93StorageInspectorViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, assign) K93StorageSortMode sortMode;

@property (nonatomic, copy) NSArray<K93StorageCategoryItem *> *categories;
@property (nonatomic, copy) NSArray<K93StorageBookRow *> *bookRows;
@property (nonatomic, assign) int64_t totalStorageBytes;
@property (nonatomic, assign) int64_t freeDiskBytes;
@property (nonatomic, copy, nullable) NSString *statusMessage;

@property (nonatomic, strong) UIView *summaryPanel;
@property (nonatomic, strong) UILabel *totalLabel;
@property (nonatomic, strong) UILabel *freeLabel;
@property (nonatomic, strong) K93StorageSegmentedBarView *usageBar;
@property (nonatomic, strong) NSMutableArray<UIView *> *legendSwatches;
@property (nonatomic, strong) NSMutableArray<UILabel *> *legendLabels;
@property (nonatomic, strong) UISegmentedControl *sortControl;
@property (nonatomic, strong) UIView *columnHeaderBar;
@property (nonatomic, strong) UILabel *colTitleHeader;
@property (nonatomic, strong) UILabel *colFormatHeader;
@property (nonatomic, strong) UILabel *colFileHeader;
@property (nonatomic, strong) UILabel *colCacheHeader;
@property (nonatomic, strong) UIView *headerDivider;
@property (nonatomic, strong) UITableView *tableView;
@end

@implementation K93StorageInspectorViewController

- (instancetype)initWithTheme:(nullable K93Theme *)theme {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _theme = theme ?: [K93Theme currentGlobalTheme];
        _sortMode = K93StorageSortModeFileSize;
        _categories = @[];
        _bookRows = @[];
        _legendSwatches = [NSMutableArray arrayWithCapacity:6];
        _legendLabels = [NSMutableArray arrayWithCapacity:6];
        self.title = @"Storage Inspector";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.automaticallyAdjustsScrollViewInsets = NO;

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                      target:self
                                                      action:@selector(reloadStorageMetrics)];

    [self buildSummaryPanel];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.opaque = YES;
    self.tableView.rowHeight = 44.0;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.tableView registerClass:[K93StorageBookCell class] forCellReuseIdentifier:@"StorageBookCell"];
    [self.view addSubview:self.tableView];

    [self applyThemeStyling];
    [self reloadStorageMetrics];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
}

- (void)buildSummaryPanel {
    self.summaryPanel = [[UIView alloc] initWithFrame:CGRectZero];
    self.summaryPanel.opaque = YES;
    [self.view addSubview:self.summaryPanel];

    self.totalLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.totalLabel.font = [UIFont fontWithName:@"Georgia-Bold" size:17.0] ?: [UIFont boldSystemFontOfSize:17.0];
    self.totalLabel.opaque = YES;
    [self.summaryPanel addSubview:self.totalLabel];

    self.freeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.freeLabel.font = [UIFont systemFontOfSize:12.5];
    self.freeLabel.textAlignment = NSTextAlignmentRight;
    self.freeLabel.opaque = YES;
    [self.summaryPanel addSubview:self.freeLabel];

    self.usageBar = [[K93StorageSegmentedBarView alloc] initWithFrame:CGRectZero];
    [self.summaryPanel addSubview:self.usageBar];

    for (NSInteger i = 0; i < 6; i++) {
        UIView *sw = [[UIView alloc] initWithFrame:CGRectZero];
        sw.opaque = YES;
        [self.summaryPanel addSubview:sw];
        [self.legendSwatches addObject:sw];

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
        lbl.font = [UIFont systemFontOfSize:12.0];
        lbl.lineBreakMode = NSLineBreakByTruncatingTail;
        lbl.opaque = YES;
        [self.summaryPanel addSubview:lbl];
        [self.legendLabels addObject:lbl];
    }

    self.sortControl = [[UISegmentedControl alloc] initWithItems:@[@"File Size", @"Cache Size", @"Title", @"Format"]];
    self.sortControl.selectedSegmentIndex = 0;
    [self.sortControl addTarget:self action:@selector(sortModeChanged:) forControlEvents:UIControlEventValueChanged];
    [self.summaryPanel addSubview:self.sortControl];

    self.columnHeaderBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.columnHeaderBar.opaque = YES;
    [self.summaryPanel addSubview:self.columnHeaderBar];

    UIFont *hdrFont = [UIFont boldSystemFontOfSize:11.0];
    self.colTitleHeader = [[UILabel alloc] initWithFrame:CGRectZero];
    self.colTitleHeader.font = hdrFont;
    self.colTitleHeader.text = @"BOOK";
    self.colTitleHeader.opaque = YES;
    [self.columnHeaderBar addSubview:self.colTitleHeader];

    self.colFormatHeader = [[UILabel alloc] initWithFrame:CGRectZero];
    self.colFormatHeader.font = hdrFont;
    self.colFormatHeader.text = @"FMT";
    self.colFormatHeader.textAlignment = NSTextAlignmentCenter;
    self.colFormatHeader.opaque = YES;
    [self.columnHeaderBar addSubview:self.colFormatHeader];

    self.colFileHeader = [[UILabel alloc] initWithFrame:CGRectZero];
    self.colFileHeader.font = hdrFont;
    self.colFileHeader.text = @"FILE";
    self.colFileHeader.textAlignment = NSTextAlignmentRight;
    self.colFileHeader.opaque = YES;
    [self.columnHeaderBar addSubview:self.colFileHeader];

    self.colCacheHeader = [[UILabel alloc] initWithFrame:CGRectZero];
    self.colCacheHeader.font = hdrFont;
    self.colCacheHeader.text = @"CACHE";
    self.colCacheHeader.textAlignment = NSTextAlignmentRight;
    self.colCacheHeader.opaque = YES;
    [self.columnHeaderBar addSubview:self.colCacheHeader];

    self.headerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerDivider.opaque = YES;
    [self.summaryPanel addSubview:self.headerDivider];
}

- (void)applyThemeStyling {
    UIColor *bg = self.theme.libraryBackgroundColor;
    UIColor *card = self.theme.libraryCardColor;
    self.view.backgroundColor = bg;
    self.summaryPanel.backgroundColor = bg;
    self.totalLabel.backgroundColor = bg;
    self.totalLabel.textColor = self.theme.textColor;
    self.freeLabel.backgroundColor = bg;
    self.freeLabel.textColor = self.theme.secondaryTextColor;
    self.usageBar.trackColor = self.theme.progressTrackColor;
    self.usageBar.borderColor = self.theme.borderColor;
    self.sortControl.tintColor = self.theme.accentColor;

    for (UILabel *lbl in self.legendLabels) {
        lbl.backgroundColor = bg;
        lbl.textColor = self.theme.textColor;
    }

    self.columnHeaderBar.backgroundColor = card;
    self.colTitleHeader.backgroundColor = card;
    self.colTitleHeader.textColor = self.theme.secondaryTextColor;
    self.colFormatHeader.backgroundColor = card;
    self.colFormatHeader.textColor = self.theme.secondaryTextColor;
    self.colFileHeader.backgroundColor = card;
    self.colFileHeader.textColor = self.theme.secondaryTextColor;
    self.colCacheHeader.backgroundColor = card;
    self.colCacheHeader.textColor = self.theme.secondaryTextColor;
    self.headerDivider.backgroundColor = self.theme.borderColor;

    self.tableView.backgroundColor = bg;
    self.tableView.separatorColor = self.theme.borderColor;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat h = CGRectGetHeight(self.view.bounds);
    CGFloat topY = self.topLayoutGuide.length;
    CGFloat pad = 16.0;
    CGFloat hairline = 1.0 / [UIScreen mainScreen].scale;

    CGFloat summaryH = 228.0;
    self.summaryPanel.frame = CGRectMake(0.0, topY, w, summaryH);

    CGFloat freeW = 150.0;
    self.totalLabel.frame = CGRectMake(pad, 12.0, MAX(120.0, w - pad * 2.0 - freeW - 8.0), 22.0);
    self.freeLabel.frame = CGRectMake(w - pad - freeW, 14.0, freeW, 18.0);

    self.usageBar.frame = CGRectMake(pad, 42.0, MAX(100.0, w - pad * 2.0), 24.0);

    /* 2 columns x 3 rows legend */
    CGFloat legTop = 76.0;
    CGFloat colGap = 14.0;
    CGFloat colW = floor((w - pad * 2.0 - colGap) * 0.5);
    for (NSInteger i = 0; i < 6; i++) {
        NSInteger col = i % 2;
        NSInteger row = i / 2;
        CGFloat x = pad + col * (colW + colGap);
        CGFloat y = legTop + row * 22.0;
        self.legendSwatches[(NSUInteger)i].frame = CGRectMake(x, y + 4.0, 10.0, 10.0);
        self.legendLabels[(NSUInteger)i].frame = CGRectMake(x + 16.0, y, MAX(40.0, colW - 16.0), 18.0);
    }

    self.sortControl.frame = CGRectMake(pad, 150.0, MAX(140.0, w - pad * 2.0), 28.0);

    CGFloat colBarY = 192.0;
    CGFloat colBarH = 35.0;
    self.columnHeaderBar.frame = CGRectMake(0.0, colBarY, w, colBarH);
    CGFloat tPad = 14.0;
    CGFloat cacheW = 76.0;
    CGFloat fileW = 82.0;
    CGFloat fmtW = 46.0;
    CGFloat cacheX = w - tPad - cacheW;
    CGFloat fileX = cacheX - 8.0 - fileW;
    CGFloat fmtX = fileX - 10.0 - fmtW;
    CGFloat titleW = MAX(80.0, fmtX - tPad - 10.0);

    self.colTitleHeader.frame = CGRectMake(tPad, 9.0, titleW, 17.0);
    self.colFormatHeader.frame = CGRectMake(fmtX, 9.0, fmtW, 17.0);
    self.colFileHeader.frame = CGRectMake(fileX, 9.0, fileW, 17.0);
    self.colCacheHeader.frame = CGRectMake(cacheX, 9.0, cacheW, 17.0);

    self.headerDivider.frame = CGRectMake(0.0, summaryH - hairline, w, hairline);

    self.tableView.frame = CGRectMake(0.0, topY + summaryH, w, MAX(0.0, h - topY - summaryH));
}

- (void)reloadStorageMetrics {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        K93LibraryManager *mgr = [K93LibraryManager sharedManager];
        K93Database *db = mgr.database;
        NSString *rootDir = mgr.rootDirectory ?: K93DefaultLibraryDirectory;

        NSArray<K93Book *> *allBooks = [db allBooksSortedBy:K93SortOrderSize searchQuery:nil] ?: @[];
        int64_t booksBytes = 0;
        int64_t audioBytes = 0;
        NSMutableArray<K93StorageBookRow *> *rows = [NSMutableArray arrayWithCapacity:allBooks.count];

        for (K93Book *b in allBooks) {
            int64_t sz = (b.fileSize > 0) ? b.fileSize : k93_fileSizeBytes(b.filePath);
            if (K93BookFormatIsAudiobook(b.format)) {
                audioBytes += sz;
            } else {
                booksBytes += sz;
            }
            K93StorageBookRow *r = [[K93StorageBookRow alloc] init];
            r.book = b;
            r.title = b.title.length > 0 ? b.title : (b.fileName ?: @"Untitled");
            r.formatBadge = K93BookFormatBadgeTitle(b.format);
            r.fileSize = sz;
            r.cacheSize = [mgr coverCacheBytesForBook:b];
            [rows addObject:r];
        }

        int64_t coverBytes = k93_directorySizeBytes(mgr.coversDirectory);
        int64_t dictsBytes = k93_directorySizeBytes([rootDir stringByAppendingPathComponent:@".dicts"]);
        int64_t fontsBytes = k93_directorySizeBytes([rootDir stringByAppendingPathComponent:@".fonts"]);

        NSString *dbPath = db.databasePath ?: K93DefaultDatabasePath;
        int64_t dbBytes = k93_fileSizeBytes(dbPath)
                        + k93_fileSizeBytes([dbPath stringByAppendingString:@"-wal"])
                        + k93_fileSizeBytes([dbPath stringByAppendingString:@"-shm"]);

        int64_t freeBytes = 0;
        NSDictionary *fsAttrs = [[NSFileManager defaultManager] attributesOfFileSystemForPath:rootDir error:nil];
        if (fsAttrs[NSFileSystemFreeSize]) {
            freeBytes = [fsAttrs[NSFileSystemFreeSize] longLongValue];
        }

        K93StorageCategoryItem *(^mkCat)(NSString *, UIColor *, int64_t) = ^(NSString *name, UIColor *col, int64_t bytes) {
            K93StorageCategoryItem *item = [[K93StorageCategoryItem alloc] init];
            item.name = name;
            item.color = col;
            item.bytes = bytes;
            return item;
        };

        NSArray<K93StorageCategoryItem *> *cats = @[
            mkCat(@"Books",        [UIColor colorWithRed:0.16 green:0.44 blue:0.72 alpha:1.0], booksBytes),
            mkCat(@"Audiobooks",   [UIColor colorWithRed:0.74 green:0.31 blue:0.18 alpha:1.0], audioBytes),
            mkCat(@"Cover Cache",  [UIColor colorWithRed:0.78 green:0.47 blue:0.12 alpha:1.0], coverBytes),
            mkCat(@"Dictionaries", [UIColor colorWithRed:0.09 green:0.52 blue:0.56 alpha:1.0], dictsBytes),
            mkCat(@"Fonts",        [UIColor colorWithRed:0.55 green:0.27 blue:0.70 alpha:1.0], fontsBytes),
            mkCat(@"SQLite DB",    [UIColor colorWithRed:0.16 green:0.54 blue:0.39 alpha:1.0], dbBytes)
        ];
        int64_t total = booksBytes + audioBytes + coverBytes + dictsBytes + fontsBytes + dbBytes;

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            s.categories = cats;
            s.totalStorageBytes = total;
            s.freeDiskBytes = freeBytes;
            s.bookRows = [s sortedRowsFromRows:rows];
            [s updateSummaryLabels];
            [s.tableView reloadData];
        });
    });
}

- (NSArray<K93StorageBookRow *> *)sortedRowsFromRows:(NSArray<K93StorageBookRow *> *)rows {
    K93StorageSortMode mode = self.sortMode;
    return [rows sortedArrayUsingComparator:^NSComparisonResult(K93StorageBookRow *a, K93StorageBookRow *b) {
        if (mode == K93StorageSortModeFileSize) {
            if (a.fileSize != b.fileSize) return (a.fileSize > b.fileSize) ? NSOrderedAscending : NSOrderedDescending;
        } else if (mode == K93StorageSortModeCacheSize) {
            if (a.cacheSize != b.cacheSize) return (a.cacheSize > b.cacheSize) ? NSOrderedAscending : NSOrderedDescending;
            if (a.fileSize != b.fileSize) return (a.fileSize > b.fileSize) ? NSOrderedAscending : NSOrderedDescending;
        } else if (mode == K93StorageSortModeFormat) {
            NSComparisonResult fcmp = [a.formatBadge localizedCaseInsensitiveCompare:b.formatBadge];
            if (fcmp != NSOrderedSame) return fcmp;
        }
        return [a.title localizedCaseInsensitiveCompare:b.title];
    }];
}

- (void)updateSummaryLabels {
    self.totalLabel.text = [NSString stringWithFormat:@"Total: %@", k93_storageFormatBytes(self.totalStorageBytes)];
    self.freeLabel.text = (self.freeDiskBytes > 0)
        ? [NSString stringWithFormat:@"%@ free", k93_storageFormatBytes(self.freeDiskBytes)]
        : @"";
    self.usageBar.categories = self.categories;

    for (NSUInteger i = 0; i < 6 && i < self.categories.count; i++) {
        K93StorageCategoryItem *cat = self.categories[i];
        self.legendSwatches[i].backgroundColor = cat.color;
        if (self.totalStorageBytes > 0 && cat.bytes > 0) {
            double pct = ((double)cat.bytes / (double)self.totalStorageBytes) * 100.0;
            NSString *pctStr = (pct < 1.0) ? @"<1%" : [NSString stringWithFormat:@"%.0f%%", pct];
            self.legendLabels[i].text = [NSString stringWithFormat:@"%@: %@ (%@)",
                                         cat.name, k93_storageFormatBytes(cat.bytes), pctStr];
        } else {
            self.legendLabels[i].text = [NSString stringWithFormat:@"%@: %@",
                                         cat.name, k93_storageFormatBytes(cat.bytes)];
        }
    }
}

- (void)sortModeChanged:(UISegmentedControl *)sender {
    self.sortMode = (K93StorageSortMode)sender.selectedSegmentIndex;
    self.bookRows = [self sortedRowsFromRows:self.bookRows];
    [self.tableView reloadData];
}

#pragma mark - UITableViewDataSource & Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.bookRows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93StorageBookCell *cell = [tableView dequeueReusableCellWithIdentifier:@"StorageBookCell" forIndexPath:indexPath];
    K93StorageBookRow *row = self.bookRows[(NSUInteger)indexPath.row];
    [cell applyTheme:self.theme];
    cell.titleLabel.text = row.title;
    cell.formatPill.text = row.formatBadge;
    cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:row.book.format];
    cell.fileSizeLabel.text = k93_storageFormatBytes(row.fileSize);
    cell.cacheSizeLabel.text = (row.cacheSize > 0) ? k93_storageFormatBytes(row.cacheSize) : @"0 B";
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row >= self.bookRows.count) return;
    K93StorageBookRow *row = self.bookRows[(NSUInteger)indexPath.row];
    K93Book *book = row.book;
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];

    NSString *msg = [NSString stringWithFormat:@"Format: %@  |  File: %@  |  Cache: %@",
                     row.formatBadge,
                     k93_storageFormatBytes(row.fileSize),
                     k93_storageFormatBytes(row.cacheSize)];
    UIAlertController *sheet =
        [UIAlertController alertControllerWithTitle:row.title
                                            message:msg
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Clear Book Cache"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [[K93LibraryManager sharedManager] clearCacheForBook:book];
        [weakSelf reloadStorageMetrics];
        if (weakSelf.onStorageChanged) weakSelf.onStorageChanged();
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Reset Book Stats"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [[K93Database sharedDatabase] resetReadingStatsForBookId:book.bookId];
        if (weakSelf.onStorageChanged) weakSelf.onStorageChanged();
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Delete Book"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf confirmDeleteBook:book];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    sheet.popoverPresentationController.sourceView = cell ?: tableView;
    sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : CGRectMake(tableView.bounds.size.width * 0.5, 22.0, 1.0, 1.0);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)confirmDeleteBook:(K93Book *)book {
    if (!book) return;
    NSString *title = book.title.length > 0 ? book.title : (book.fileName ?: @"Book");
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Delete Book?"
                                            message:[NSString stringWithFormat:@"Permanently delete \"%@\" (%@) from this iPad?",
                                                     title, k93_storageFormatBytes(book.fileSize)]
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        K93AudiobookSession *session = [K93AudiobookSession sharedSession];
        if (session.hasActiveBook && [session.book.filePath isEqualToString:book.filePath]) {
            [session closeSession];
        }
        NSError *err = nil;
        [[K93LibraryManager sharedManager] deleteBook:book error:&err];
        [weakSelf reloadStorageMetrics];
        if (weakSelf.onStorageChanged) weakSelf.onStorageChanged();
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
