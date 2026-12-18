#import "K93TOCBookmarksViewController.h"
#import "K93ModalDismissHelper.h"

static NSAttributedString *k93_attributedSearchSnippet(NSString *snippet,
                                                       NSString *query,
                                                       UIFont *regularFont,
                                                       UIFont *boldFont,
                                                       UIColor *textColor) {
    NSString *safeSnip = snippet ?: @"";
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:safeSnip
                                                                             attributes:@{
        NSFontAttributeName: regularFont,
        NSForegroundColorAttributeName: textColor
    }];
    NSString *trimmedQuery = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (safeSnip.length == 0 || trimmedQuery.length == 0) {
        return attr;
    }

    NSStringCompareOptions opts = (NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch);
    NSArray<NSString *> *rawTokens = [trimmedQuery componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    if (rawTokens.count > 1) {
        [tokens addObject:trimmedQuery];
    }
    for (NSString *t in rawTokens) {
        if (t.length > 0) {
            [tokens addObject:t];
        }
    }

    NSUInteger len = safeSnip.length;
    for (NSString *tok in tokens) {
        NSUInteger loc = 0;
        while (loc < len) {
            NSRange found = [safeSnip rangeOfString:tok options:opts range:NSMakeRange(loc, len - loc)];
            if (found.location == NSNotFound || found.length == 0) break;
            [attr addAttribute:NSFontAttributeName value:boldFont range:found];
            loc = NSMaxRange(found);
        }
    }
    return attr;
}

static UIImage *k93_tocEmptyIcon(NSInteger segmentIndex) {
    CGSize sz = CGSizeMake(44.0, 44.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 2.0);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    if (segmentIndex == 0) {
        /* TOC lines */
        CGFloat ys[4] = {12.0, 19.0, 26.0, 33.0};
        for (int i = 0; i < 4; i++) {
            CGContextFillEllipseInRect(ctx, CGRectMake(8.0, ys[i] - 1.5, 3.0, 3.0));
            CGContextMoveToPoint(ctx, 15.0, ys[i]);
            CGContextAddLineToPoint(ctx, (i % 2 == 1) ? 31.0 : 36.0, ys[i]);
            CGContextStrokePath(ctx);
        }
    } else if (segmentIndex == 1) {
        /* Bookmark ribbon */
        CGContextMoveToPoint(ctx, 13.0, 8.0);
        CGContextAddLineToPoint(ctx, 31.0, 8.0);
        CGContextAddLineToPoint(ctx, 31.0, 36.0);
        CGContextAddLineToPoint(ctx, 22.0, 28.0);
        CGContextAddLineToPoint(ctx, 13.0, 36.0);
        CGContextClosePath(ctx);
        CGContextStrokePath(ctx);
    } else if (segmentIndex == 2) {
        /* Highlight pen */
        CGContextMoveToPoint(ctx, 27.0, 9.0);
        CGContextAddLineToPoint(ctx, 35.0, 17.0);
        CGContextAddLineToPoint(ctx, 17.0, 35.0);
        CGContextAddLineToPoint(ctx, 9.0, 35.0);
        CGContextAddLineToPoint(ctx, 9.0, 27.0);
        CGContextClosePath(ctx);
        CGContextStrokePath(ctx);
    } else {
        /* Magnifying glass */
        CGContextStrokeEllipseInRect(ctx, CGRectMake(9.0, 9.0, 19.0, 19.0));
        CGContextMoveToPoint(ctx, 25.5, 25.5);
        CGContextAddLineToPoint(ctx, 35.0, 35.0);
        CGContextStrokePath(ctx);
    }

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@interface K93TOCBookmarksViewController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property (nonatomic, strong) NSMutableArray<K93TOCItem *> *flatTOC;
@property (nonatomic, strong) NSMutableArray<K93Bookmark *> *bookmarks;
@property (nonatomic, strong) NSMutableArray<K93Highlight *> *highlights;
@property (nonatomic, strong) NSMutableArray<K93AudioNote *> *audioNotes;
@property (nonatomic, strong) NSArray<K93SearchResult *> *searchResults;
@property (nonatomic, assign) BOOL searchEnabled;
@property (nonatomic, copy, readwrite) NSString *activeSearchQuery;
@property (nonatomic, strong) dispatch_queue_t searchQueue;
@property (nonatomic, assign) NSUInteger searchGeneration;
@property (nonatomic, assign) BOOL isSearching;
@property (nonatomic, strong) UILabel *searchStatusFooterLabel;

@property (nonatomic, strong) UISegmentedControl *segmentControl;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UITableView *tableView;

@property (nonatomic, strong) UIView *emptyStateView;
@property (nonatomic, strong) UIImageView *emptyIconView;
@property (nonatomic, strong) UILabel *emptyTitleLabel;
@property (nonatomic, strong) UILabel *emptySubtitleLabel;
@end

@implementation K93TOCBookmarksViewController

- (instancetype)initWithTOCItems:(NSArray<K93TOCItem *> *)tocItems
                       bookmarks:(NSArray<K93Bookmark *> *)bookmarks
                      highlights:(NSArray<K93Highlight *> *)highlights
                   searchEnabled:(BOOL)searchEnabled {
    return [self initWithTOCItems:tocItems
                        bookmarks:bookmarks
                       highlights:highlights
                       audioNotes:nil
                    searchEnabled:searchEnabled];
}

- (instancetype)initWithTOCItems:(NSArray<K93TOCItem *> *)tocItems
                       bookmarks:(NSArray<K93Bookmark *> *)bookmarks
                      highlights:(NSArray<K93Highlight *> *)highlights
                      audioNotes:(nullable NSArray<K93AudioNote *> *)audioNotes
                   searchEnabled:(BOOL)searchEnabled {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _flatTOC = [NSMutableArray array];
        [self flattenTOC:tocItems into:_flatTOC];
        _bookmarks = [bookmarks mutableCopy] ?: [NSMutableArray array];
        _highlights = [highlights mutableCopy] ?: [NSMutableArray array];
        _audioNotes = [audioNotes mutableCopy] ?: [NSMutableArray array];
        _searchResults = @[];
        _searchEnabled = searchEnabled;
        _activeSearchQuery = @"";
        _searchQueue = dispatch_queue_create("org.olekkut.k93reader.inbook-search", DISPATCH_QUEUE_SERIAL);
        _searchGeneration = 0;
        _isSearching = NO;
        _currentChapterIndex = -1;
        _currentPageIndex = -1;
        _initialSegmentIndex = 0;
        self.title = @"Navigation";
    }
    return self;
}

- (void)flattenTOC:(NSArray<K93TOCItem *> *)items into:(NSMutableArray<K93TOCItem *> *)outArr {
    for (K93TOCItem *item in items) {
        [outArr addObject:item];
        if (item.children.count > 0) {
            [self flattenTOC:item.children into:outArr];
        }
    }
}

- (K93Theme *)resolvedTheme {
    return self.theme ?: [K93Theme currentGlobalTheme];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    K93Theme *theme = [self resolvedTheme];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(closeModal)];

    NSString *seg0Title = self.isAudiobookMode ? @"Chapters" : @"Contents";
    NSString *seg2Title = (self.isAudiobookMode || (self.audioNotes.count > 0 && self.highlights.count == 0))
        ? @"Audio Notes"
        : @"Highlights";
    NSArray *segItems = self.searchEnabled
        ? @[seg0Title, @"Bookmarks", seg2Title, @"Search"]
        : @[seg0Title, @"Bookmarks", seg2Title];
    self.segmentControl = [[UISegmentedControl alloc] initWithItems:segItems];
    NSInteger clampedSeg = MAX(0, MIN(self.initialSegmentIndex, (NSInteger)segItems.count - 1));
    self.segmentControl.selectedSegmentIndex = clampedSeg;
    [self.segmentControl addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.segmentControl;

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    self.searchBar.placeholder = @"Search inside book...";
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.delegate = self;
    self.searchBar.hidden = YES;
    [self.view addSubview:self.searchBar];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 60.0;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.tableView];

    self.searchStatusFooterLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 320.0, 38.0)];
    self.searchStatusFooterLabel.font = [UIFont systemFontOfSize:12.5];
    self.searchStatusFooterLabel.textAlignment = NSTextAlignmentCenter;

    /* Crisp Empty State View */
    self.emptyStateView = [[UIView alloc] initWithFrame:CGRectZero];
    self.emptyIconView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.emptyIconView.contentMode = UIViewContentModeCenter;
    [self.emptyStateView addSubview:self.emptyIconView];

    self.emptyTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.emptyTitleLabel.font = [UIFont boldSystemFontOfSize:16.0];
    self.emptyTitleLabel.textAlignment = NSTextAlignmentCenter;
    [self.emptyStateView addSubview:self.emptyTitleLabel];

    self.emptySubtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.emptySubtitleLabel.font = [UIFont systemFontOfSize:13.5];
    self.emptySubtitleLabel.textAlignment = NSTextAlignmentCenter;
    self.emptySubtitleLabel.numberOfLines = 0;
    [self.emptyStateView addSubview:self.emptySubtitleLabel];

    self.tableView.backgroundView = self.emptyStateView;

    [self applyThemeStyling:theme];
    [self updateEmptyState];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
    if (self.searchEnabled && self.segmentControl.selectedSegmentIndex == 3) {
        [self.searchBar becomeFirstResponder];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    self.searchGeneration++;
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
}

- (void)dealloc {
    self.searchGeneration++;
    _searchBar.delegate = nil;
    _tableView.dataSource = nil;
    _tableView.delegate = nil;
}

- (void)applyThemeStyling:(K93Theme *)theme {
    self.view.backgroundColor = theme.elevatedColor;
    self.tableView.backgroundColor = theme.elevatedColor;
    self.tableView.separatorColor = theme.hairlineColor;
    self.segmentControl.tintColor = theme.accentColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = theme.elevatedColor;
        bar.tintColor = theme.accentColor;
        bar.translucent = NO;
    }

    self.searchBar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
    self.searchBar.keyboardAppearance = theme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    self.searchBar.tintColor = theme.accentColor;
    self.searchBar.backgroundColor = theme.elevatedColor;

    self.emptyIconView.tintColor = [theme.mutedColor colorWithAlphaComponent:0.55];
    self.emptyTitleLabel.textColor = theme.inkColor;
    self.emptySubtitleLabel.textColor = theme.mutedColor;
    self.searchStatusFooterLabel.textColor = theme.mutedColor;
    self.searchStatusFooterLabel.backgroundColor = theme.elevatedColor;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat h = CGRectGetHeight(self.view.bounds);
    CGFloat topY = self.topLayoutGuide.length;

    BOOL showSearch = (self.searchEnabled && self.segmentControl.selectedSegmentIndex == 3);
    self.searchBar.hidden = !showSearch;
    CGFloat searchH = showSearch ? 44.0 : 0.0;
    self.searchBar.frame = CGRectMake(0.0, topY, w, searchH);
    self.tableView.frame = CGRectMake(0.0, topY + searchH, w, MAX(0.0, h - topY - searchH));

    CGFloat tw = CGRectGetWidth(self.tableView.bounds);
    CGFloat th = CGRectGetHeight(self.tableView.bounds);
    self.emptyStateView.frame = CGRectMake(0.0, 0.0, tw, th);
    CGFloat cy = MAX(60.0, th * 0.36);
    self.emptyIconView.frame = CGRectMake((tw - 44.0) * 0.5, cy - 22.0, 44.0, 44.0);
    self.emptyTitleLabel.frame = CGRectMake(28.0, cy + 32.0, MAX(120.0, tw - 56.0), 22.0);
    self.emptySubtitleLabel.frame = CGRectMake(36.0, cy + 58.0, MAX(120.0, tw - 72.0), 44.0);
}

- (void)closeModal {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateEmptyState {
    NSInteger seg = self.segmentControl.selectedSegmentIndex;
    NSInteger count = [self tableView:self.tableView numberOfRowsInSection:0];

    if (seg == 3 && count > 0) {
        self.searchStatusFooterLabel.text = self.isSearching
            ? @"Searching..."
            : [NSString stringWithFormat:@"%ld %@ found",
               (long)count, (count == 1 ? @"match" : @"matches")];
        self.tableView.tableFooterView = self.searchStatusFooterLabel;
    } else {
        self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    }

    self.emptyStateView.hidden = (count > 0);
    if (count > 0) return;

    self.emptyIconView.image = k93_tocEmptyIcon(seg);
    switch (seg) {
        case 0:
            self.emptyTitleLabel.text = @"No Table of Contents";
            self.emptySubtitleLabel.text = @"This book does not contain an embedded chapter index.";
            break;
        case 1:
            self.emptyTitleLabel.text = @"No Bookmarks Yet";
            self.emptySubtitleLabel.text = self.isAudiobookMode
                ? @"Sleep timer bookmarks and saved audio positions appear here."
                : @"Tap the ribbon icon in the reader bar to bookmark any page.";
            break;
        case 2:
            if (self.isAudiobookMode) {
                self.emptyTitleLabel.text = @"No Audio Notes Yet";
                self.emptySubtitleLabel.text = @"Tap + MM:SS in the audio player to save a timestamped note.";
            } else {
                self.emptyTitleLabel.text = @"No Highlights Yet";
                self.emptySubtitleLabel.text = @"Long-press any word while reading to save passages and notes.";
            }
            break;
        case 3: {
            NSString *trimmed = [self.activeSearchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (self.isSearching && trimmed.length >= 2) {
                self.emptyTitleLabel.text = @"Searching...";
                self.emptySubtitleLabel.text = [NSString stringWithFormat:@"Looking for \"%@\" across chapters.", trimmed];
            } else if (trimmed.length >= 2) {
                self.emptyTitleLabel.text = @"No Matches Found";
                self.emptySubtitleLabel.text = [NSString stringWithFormat:@"No occurrences of \"%@\" in this book.",
                                                trimmed];
            } else {
                self.emptyTitleLabel.text = @"Search Inside Book";
                self.emptySubtitleLabel.text = @"Enter at least 2 characters to search across chapters.";
            }
            break;
        }
        default:
            break;
    }
}

- (void)segmentChanged:(UISegmentedControl *)sender {
    (void)sender;
    [self.view setNeedsLayout];
    if (self.searchEnabled && self.segmentControl.selectedSegmentIndex == 3) {
        [self.searchBar becomeFirstResponder];
    } else {
        [self.searchBar resignFirstResponder];
    }
    [self.tableView reloadData];
    [self updateEmptyState];
}

#pragma mark - UISearchBarDelegate (Async 200ms Debounced Background Search)

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    [self scheduleAsyncSearchWithQuery:(searchBar.text ?: @"") debounceSeconds:0.0];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    (void)searchBar;
    [self scheduleAsyncSearchWithQuery:(searchText ?: @"") debounceSeconds:0.20];
}

- (void)scheduleAsyncSearchWithQuery:(NSString *)query debounceSeconds:(double)debounceSeconds {
    NSString *raw = query ?: @"";
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.activeSearchQuery = raw;
    NSUInteger gen = ++self.searchGeneration;

    if (!self.searchHandler || trimmed.length < 2) {
        self.isSearching = NO;
        self.searchResults = @[];
        [self.tableView reloadData];
        [self updateEmptyState];
        return;
    }

    self.isSearching = YES;
    [self updateEmptyState];

    K93SearchHandlerBlock handler = [self.searchHandler copy];
    NSString *queryCopy = [trimmed copy];
    __weak typeof(self) weakSelf = self;

    void (^dispatchWork)(void) = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.searchGeneration != gen) return;
        dispatch_async(s.searchQueue, ^{
            NSArray<K93SearchResult *> *hits = nil;
            @autoreleasepool {
                hits = handler(queryCopy) ?: @[];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) mainSelf = weakSelf;
                if (!mainSelf || mainSelf.searchGeneration != gen) return;
                mainSelf.isSearching = NO;
                mainSelf.searchResults = hits;
                [mainSelf.tableView reloadData];
                [mainSelf updateEmptyState];
            });
        });
    };

    if (debounceSeconds > 0.001) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(debounceSeconds * (double)NSEC_PER_SEC)),
                       dispatch_get_main_queue(),
                       dispatchWork);
    } else {
        dispatchWork();
    }
}

#pragma mark - UITableViewDataSource

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    switch (self.segmentControl.selectedSegmentIndex) {
        case 0: return (NSInteger)self.flatTOC.count;
        case 1: return (NSInteger)self.bookmarks.count;
        case 2: return (NSInteger)(self.highlights.count + self.audioNotes.count);
        case 3: return (NSInteger)self.searchResults.count;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"K93NavCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
    }

    K93Theme *theme = [self resolvedTheme];
    cell.backgroundColor = theme.surfaceColor;
    cell.contentView.backgroundColor = theme.surfaceColor;
    cell.textLabel.attributedText = nil;
    cell.textLabel.numberOfLines = 1;
    cell.textLabel.textColor = theme.textColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15.0];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12.0];
    cell.detailTextLabel.textColor = theme.secondaryTextColor;
    cell.indentationLevel = 0;
    cell.indentationWidth = 18.0;
    cell.accessoryType = UITableViewCellAccessoryNone;

    UIView *selBg = [[UIView alloc] initWithFrame:CGRectZero];
    selBg.backgroundColor = [theme.accentColor colorWithAlphaComponent:theme.isDark ? 0.22 : 0.12];
    cell.selectedBackgroundView = selBg;

    NSUInteger row = (NSUInteger)indexPath.row;
    switch (self.segmentControl.selectedSegmentIndex) {
        case 0: {
            K93TOCItem *item = self.flatTOC[row];
            cell.textLabel.text = item.title.length > 0 ? item.title : @"Untitled";
            cell.indentationLevel = MIN(4, MAX(0, item.level));
            BOOL isCurrent = ((self.currentChapterIndex >= 0 && item.chapterIndex == self.currentChapterIndex && item.pageIndex < 0) ||
                              (self.currentPageIndex >= 0 && item.pageIndex >= 0 && item.pageIndex == self.currentPageIndex));
            if (isCurrent) {
                cell.textLabel.font = [UIFont boldSystemFontOfSize:15.0];
                cell.textLabel.textColor = theme.accentColor;
                cell.accessoryType = UITableViewCellAccessoryCheckmark;
                cell.tintColor = theme.accentColor;
            }
            if (self.isAudiobookMode && item.pageIndex >= 0) {
                cell.detailTextLabel.text = K93FormatDurationSeconds((double)item.pageIndex);
            } else if (item.pageIndex >= 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Page %ld", (long)(item.pageIndex + 1)];
            } else {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Chapter %ld", (long)(item.chapterIndex + 1)];
            }
            break;
        }
        case 1: {
            K93Bookmark *bm = self.bookmarks[row];
            if (bm.timestampSeconds >= 0.0) {
                NSString *ts = K93FormatDurationSeconds(bm.timestampSeconds);
                cell.textLabel.text = bm.label.length > 0
                    ? [NSString stringWithFormat:@"%@  (%@)", bm.label, ts]
                    : ts;
                cell.detailTextLabel.text = bm.excerpt.length > 0 ? bm.excerpt : [NSString stringWithFormat:@"Audio position %@", ts];
            } else {
                cell.textLabel.text = bm.label.length > 0
                    ? bm.label
                    : [NSString stringWithFormat:@"Page %ld", (long)(bm.pageIndex + 1)];
                cell.detailTextLabel.text = bm.excerpt ?: @"";
            }
            break;
        }
        case 2: {
            if (row < self.highlights.count) {
                K93Highlight *hl = self.highlights[row];
                cell.textLabel.text = hl.selectedText.length > 0 ? hl.selectedText : @"Highlight";
                if (hl.note.length > 0) {
                    cell.detailTextLabel.text = [NSString stringWithFormat:@"Page %ld   %@",
                                                 (long)(hl.pageIndex + 1), hl.note];
                } else {
                    cell.detailTextLabel.text = [NSString stringWithFormat:@"Page %ld", (long)(hl.pageIndex + 1)];
                }
            } else {
                NSUInteger aIdx = row - self.highlights.count;
                if (aIdx < self.audioNotes.count) {
                    K93AudioNote *an = self.audioNotes[aIdx];
                    NSString *ts = K93FormatDurationSeconds(an.timestampSeconds);
                    cell.textLabel.text = an.note.length > 0 ? an.note : [NSString stringWithFormat:@"Note at %@", ts];
                    cell.detailTextLabel.text = an.chapterTitle.length > 0
                        ? [NSString stringWithFormat:@"%@   %@", ts, an.chapterTitle]
                        : ts;
                }
            }
            break;
        }
        case 3: {
            K93SearchResult *res = self.searchResults[row];
            cell.textLabel.numberOfLines = 2;
            cell.textLabel.lineBreakMode = NSLineBreakByTruncatingTail;
            cell.textLabel.attributedText = k93_attributedSearchSnippet(res.snippet ?: @"",
                                                                        self.activeSearchQuery ?: @"",
                                                                        [UIFont systemFontOfSize:14.0],
                                                                        [UIFont boldSystemFontOfSize:14.0],
                                                                        theme.inkColor);
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@   Page %ld",
                                         res.chapterTitle ?: @"", (long)(res.pageIndex + 1)];
            break;
        }
        default:
            break;
    }
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    NSInteger seg = self.segmentControl.selectedSegmentIndex;
    return (seg == 1 || seg == 2);
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    NSUInteger row = (NSUInteger)indexPath.row;
    if (self.segmentControl.selectedSegmentIndex == 1 && row < self.bookmarks.count) {
        K93Bookmark *bm = self.bookmarks[row];
        [self.bookmarks removeObjectAtIndex:row];
        if (self.onDeleteBookmark) self.onDeleteBookmark(bm);
        [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
        [self updateEmptyState];
    } else if (self.segmentControl.selectedSegmentIndex == 2) {
        if (row < self.highlights.count) {
            K93Highlight *hl = self.highlights[row];
            [self.highlights removeObjectAtIndex:row];
            if (self.onDeleteHighlight) self.onDeleteHighlight(hl);
            [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
            [self updateEmptyState];
        } else {
            NSUInteger aIdx = row - self.highlights.count;
            if (aIdx < self.audioNotes.count) {
                K93AudioNote *an = self.audioNotes[aIdx];
                [self.audioNotes removeObjectAtIndex:aIdx];
                if (self.onDeleteAudioNote) self.onDeleteAudioNote(an);
                [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
                [self updateEmptyState];
            }
        }
    }
}

#pragma mark - UITableViewDelegate

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    return (self.segmentControl.selectedSegmentIndex == 3) ? 72.0 : 60.0;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSUInteger row = (NSUInteger)indexPath.row;
    NSInteger seg = self.segmentControl.selectedSegmentIndex;
    NSString *selectedQuery = [self.activeSearchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";

    [self dismissViewControllerAnimated:YES completion:^{
        if (seg == 0 && row < self.flatTOC.count && self.onSelectTOCItem) {
            self.onSelectTOCItem(self.flatTOC[row]);
        } else if (seg == 1 && row < self.bookmarks.count && self.onSelectBookmark) {
            self.onSelectBookmark(self.bookmarks[row]);
        } else if (seg == 2) {
            if (row < self.highlights.count && self.onSelectHighlight) {
                self.onSelectHighlight(self.highlights[row]);
            } else {
                NSUInteger aIdx = row - self.highlights.count;
                if (aIdx < self.audioNotes.count && self.onSelectAudioNote) {
                    self.onSelectAudioNote(self.audioNotes[aIdx]);
                }
            }
        } else if (seg == 3 && row < self.searchResults.count) {
            K93SearchResult *res = self.searchResults[row];
            if (self.onSelectSearchResultWithQuery) {
                self.onSelectSearchResultWithQuery(res, selectedQuery);
            } else if (self.onSelectSearchResult) {
                self.onSelectSearchResult(res);
            }
        }
    }];
}

@end
