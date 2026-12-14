#import "K93TOCBookmarksViewController.h"

@interface K93TOCBookmarksViewController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property (nonatomic, strong) NSMutableArray<K93TOCItem *> *flatTOC;
@property (nonatomic, strong) NSMutableArray<K93Bookmark *> *bookmarks;
@property (nonatomic, strong) NSMutableArray<K93Highlight *> *highlights;
@property (nonatomic, strong) NSArray<K93SearchResult *> *searchResults;
@property (nonatomic, assign) BOOL searchEnabled;

@property (nonatomic, strong) UISegmentedControl *segmentControl;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UITableView *tableView;
@end

@implementation K93TOCBookmarksViewController

- (instancetype)initWithTOCItems:(NSArray<K93TOCItem *> *)tocItems
                       bookmarks:(NSArray<K93Bookmark *> *)bookmarks
                      highlights:(NSArray<K93Highlight *> *)highlights
                   searchEnabled:(BOOL)searchEnabled {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _flatTOC = [NSMutableArray array];
        [self flattenTOC:tocItems into:_flatTOC];
        _bookmarks = [bookmarks mutableCopy] ?: [NSMutableArray array];
        _highlights = [highlights mutableCopy] ?: [NSMutableArray array];
        _searchResults = @[];
        _searchEnabled = searchEnabled;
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

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor whiteColor];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(closeModal)];

    NSArray *segItems = self.searchEnabled
        ? @[@"Contents", @"Bookmarks", @"Highlights", @"Search"]
        : @[@"Contents", @"Bookmarks", @"Highlights"];
    self.segmentControl = [[UISegmentedControl alloc] initWithItems:segItems];
    self.segmentControl.selectedSegmentIndex = 0;
    [self.segmentControl addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.segmentControl;

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    self.searchBar.placeholder = @"Search inside book...";
    self.searchBar.delegate = self;
    self.searchBar.hidden = YES;
    [self.view addSubview:self.searchBar];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 58.0;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.tableView];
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
}

- (void)closeModal {
    [self dismissViewControllerAnimated:YES completion:nil];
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
}

#pragma mark - UISearchBarDelegate

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    [self runSearchWithQuery:searchBar.text];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    (void)searchBar;
    if (searchText.length >= 2) {
        [self runSearchWithQuery:searchText];
    } else {
        self.searchResults = @[];
        [self.tableView reloadData];
    }
}

- (void)runSearchWithQuery:(NSString *)query {
    if (!self.searchHandler || query.length == 0) {
        self.searchResults = @[];
    } else {
        self.searchResults = self.searchHandler(query) ?: @[];
    }
    [self.tableView reloadData];
}

#pragma mark - UITableViewDataSource

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    switch (self.segmentControl.selectedSegmentIndex) {
        case 0: return (NSInteger)self.flatTOC.count;
        case 1: return (NSInteger)self.bookmarks.count;
        case 2: return (NSInteger)self.highlights.count;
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
    cell.textLabel.font = [UIFont systemFontOfSize:15.0];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12.0];
    cell.detailTextLabel.textColor = [UIColor grayColor];
    cell.indentationLevel = 0;
    cell.indentationWidth = 18.0;

    NSUInteger row = (NSUInteger)indexPath.row;
    switch (self.segmentControl.selectedSegmentIndex) {
        case 0: {
            K93TOCItem *item = self.flatTOC[row];
            cell.textLabel.text = item.title.length > 0 ? item.title : @"Untitled";
            cell.indentationLevel = MIN(4, MAX(0, item.level));
            if (item.pageIndex >= 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Page %ld", (long)(item.pageIndex + 1)];
            } else {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Chapter %ld", (long)(item.chapterIndex + 1)];
            }
            break;
        }
        case 1: {
            K93Bookmark *bm = self.bookmarks[row];
            cell.textLabel.text = bm.label.length > 0
                ? bm.label
                : [NSString stringWithFormat:@"Page %ld", (long)(bm.pageIndex + 1)];
            cell.detailTextLabel.text = bm.excerpt ?: @"";
            break;
        }
        case 2: {
            K93Highlight *hl = self.highlights[row];
            cell.textLabel.text = hl.selectedText.length > 0 ? hl.selectedText : @"Highlight";
            if (hl.note.length > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Page %ld · %@",
                                             (long)(hl.pageIndex + 1), hl.note];
            } else {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"Page %ld", (long)(hl.pageIndex + 1)];
            }
            break;
        }
        case 3: {
            K93SearchResult *res = self.searchResults[row];
            cell.textLabel.text = res.snippet ?: @"";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · Page %ld",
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
    } else if (self.segmentControl.selectedSegmentIndex == 2 && row < self.highlights.count) {
        K93Highlight *hl = self.highlights[row];
        [self.highlights removeObjectAtIndex:row];
        if (self.onDeleteHighlight) self.onDeleteHighlight(hl);
        [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSUInteger row = (NSUInteger)indexPath.row;
    NSInteger seg = self.segmentControl.selectedSegmentIndex;

    [self dismissViewControllerAnimated:YES completion:^{
        if (seg == 0 && row < self.flatTOC.count && self.onSelectTOCItem) {
            self.onSelectTOCItem(self.flatTOC[row]);
        } else if (seg == 1 && row < self.bookmarks.count && self.onSelectBookmark) {
            self.onSelectBookmark(self.bookmarks[row]);
        } else if (seg == 2 && row < self.highlights.count && self.onSelectHighlight) {
            self.onSelectHighlight(self.highlights[row]);
        } else if (seg == 3 && row < self.searchResults.count && self.onSelectSearchResult) {
            self.onSelectSearchResult(self.searchResults[row]);
        }
    }];
}

@end
