#import "K93OPDSViewController.h"
#import "K93OPDSClient.h"
#import "../engines/K93LibraryManager.h"

@interface K93OPDSViewController ()
@property (nonatomic, assign) BOOL isRootCatalogList;
@property (nonatomic, copy, nullable) NSString *feedURLString;
@property (nonatomic, strong) NSArray<K93OPDSCatalog *> *catalogs;
@property (nonatomic, strong, nullable) K93OPDSFeed *feed;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, copy, nullable) NSString *statusMessage;
@end

@implementation K93OPDSViewController

- (instancetype)initWithCatalogList {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _isRootCatalogList = YES;
        self.title = @"OPDS Catalogs";
    }
    return self;
}

- (instancetype)initWithFeedURL:(NSString *)urlString title:(NSString *)title {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _isRootCatalogList = NO;
        _feedURLString = [urlString copy];
        self.title = title.length > 0 ? title : @"OPDS Feed";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = 62.0;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    self.spinner.hidesWhenStopped = YES;

    if (self.isRootCatalogList) {
        self.navigationItem.leftBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(dismissSelf)];
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                          target:self
                                                          action:@selector(promptAddCatalog)];
        [self reloadCatalogs];
    } else {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:self.spinner];
        [self loadFeed:self.feedURLString];
    }
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)reloadCatalogs {
    self.catalogs = [[K93OPDSClient sharedClient] savedCatalogs];
    [self.tableView reloadData];
}

- (void)loadFeed:(NSString *)urlString {
    if (urlString.length == 0) return;
    self.statusMessage = @"Loading catalog...";
    [self.spinner startAnimating];
    [self.tableView reloadData];

    __weak typeof(self) weakSelf = self;
    [[K93OPDSClient sharedClient] fetchFeedAtURL:urlString
                                      completion:^(K93OPDSFeed * _Nullable feed, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.spinner stopAnimating];
        if (error || !feed) {
            strongSelf.statusMessage = error.localizedDescription ?: @"Failed to load OPDS feed.";
            strongSelf.feed = nil;
        } else {
            strongSelf.statusMessage = nil;
            strongSelf.feed = feed;
            if (feed.title.length > 0) {
                strongSelf.title = feed.title;
            }
        }
        [strongSelf.tableView reloadData];
    }];
}

- (void)promptAddCatalog {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Add OPDS Catalog"
                                                                   message:@"Enter a name and OPDS 1.2 Atom feed URL (HTTP or HTTPS)."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Catalog Name (e.g. Calibre-Web)";
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"http://192.168.1.10:8083/opds";
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];

    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Add" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        NSString *name = [alert.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *url = [alert.textFields[1].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (url.length > 0) {
            [[K93OPDSClient sharedClient] addCatalogWithName:name urlString:url];
            [weakSelf reloadCatalogs];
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
    if (self.feed) {
        NSInteger count = (NSInteger)self.feed.entries.count;
        if (self.feed.nextPageURL.length > 0) count += 1;
        return count > 0 ? count : 1;
    }
    return 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"K93OPDSCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
    }
    cell.textLabel.font = [UIFont systemFontOfSize:16.0];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:13.0];
    cell.detailTextLabel.textColor = [UIColor grayColor];

    if (self.isRootCatalogList) {
        K93OPDSCatalog *cat = self.catalogs[(NSUInteger)indexPath.row];
        cell.textLabel.text = cat.name;
        cell.detailTextLabel.text = cat.urlString;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    if (!self.feed || self.feed.entries.count == 0) {
        cell.textLabel.text = self.statusMessage ?: @"No entries in this catalog.";
        cell.detailTextLabel.text = @"";
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    if ((NSUInteger)indexPath.row >= self.feed.entries.count) {
        cell.textLabel.text = @"Next Page ->";
        cell.detailTextLabel.text = self.feed.nextPageURL;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    K93OPDSEntry *entry = self.feed.entries[(NSUInteger)indexPath.row];
    K93OPDSLink *acq = [entry primaryAcquisitionLink];
    cell.textLabel.text = entry.title;
    if (acq) {
        NSString *fmt = acq.suggestedExtension.uppercaseString;
        if (entry.author.length > 0) {
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · Download %@", entry.author, fmt];
        } else {
            cell.detailTextLabel.text = [NSString stringWithFormat:@"Download %@", fmt];
        }
        cell.accessoryType = UITableViewCellAccessoryDetailButton;
    } else {
        cell.detailTextLabel.text = entry.author.length > 0 ? entry.author : entry.summary;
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

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (self.isRootCatalogList) {
        K93OPDSCatalog *cat = self.catalogs[(NSUInteger)indexPath.row];
        K93OPDSViewController *vc = [[K93OPDSViewController alloc] initWithFeedURL:cat.urlString title:cat.name];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }

    if (!self.feed || self.feed.entries.count == 0) return;

    if ((NSUInteger)indexPath.row >= self.feed.entries.count) {
        if (self.feed.nextPageURL.length > 0) {
            K93OPDSViewController *vc = [[K93OPDSViewController alloc] initWithFeedURL:self.feed.nextPageURL
                                                                                 title:self.title];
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
        K93OPDSViewController *vc = [[K93OPDSViewController alloc] initWithFeedURL:nav.href title:entry.title];
        [self.navigationController pushViewController:vc animated:YES];
    }
}

- (void)downloadEntry:(K93OPDSEntry *)entry link:(K93OPDSLink *)link {
    UIAlertController *progressAlert =
        [UIAlertController alertControllerWithTitle:@"Downloading Book"
                                            message:[NSString stringWithFormat:@"%@\nStarting...", entry.title]
                                     preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:progressAlert animated:YES completion:nil];

    NSString *destDir = [K93LibraryManager sharedManager].rootDirectory;
    [[K93LibraryManager sharedManager] ensureDirectoriesExist];

    __weak typeof(self) weakSelf = self;
    [[K93OPDSClient sharedClient] downloadEntry:entry
                                           link:link
                                  intoDirectory:destDir
                                       progress:^(int64_t bytesReceived, int64_t expectedBytes) {
        if (expectedBytes > 0) {
            int pct = (int)((bytesReceived * 100) / expectedBytes);
            progressAlert.message = [NSString stringWithFormat:@"%@\n%d%% (%lld KB)",
                                     entry.title, pct, bytesReceived / 1024];
        } else {
            progressAlert.message = [NSString stringWithFormat:@"%@\n%lld KB downloaded",
                                     entry.title, bytesReceived / 1024];
        }
    } completion:^(NSString * _Nullable savedPath, NSError * _Nullable error) {
        [progressAlert dismissViewControllerAnimated:YES completion:^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (savedPath && !error) {
                [[K93LibraryManager sharedManager] refreshBookAtPath:savedPath];
                UIAlertController *done =
                    [UIAlertController alertControllerWithTitle:@"Added to Library"
                                                        message:[NSString stringWithFormat:@"Saved %@", savedPath.lastPathComponent]
                                                 preferredStyle:UIAlertControllerStyleAlert];
                [done addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [strongSelf presentViewController:done animated:YES completion:nil];
            } else {
                UIAlertController *fail =
                    [UIAlertController alertControllerWithTitle:@"Download Failed"
                                                        message:error.localizedDescription ?: @"Unknown network error"
                                                 preferredStyle:UIAlertControllerStyleAlert];
                [fail addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [strongSelf presentViewController:fail animated:YES completion:nil];
            }
        }];
    }];
}

@end
