#import "K93DiagnosticsViewController.h"
#import "K93ModulesViewController.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93HTTPClient.h"
#import "K93BookCoverGenerator.h"

#import <mach/mach.h>
#import <sys/resource.h>

static NSString *k93_diagFormatBytes(int64_t bytes) {
    if (bytes <= 0) return @"0 B";
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    if (bytes < 1024LL * 1024LL * 1024LL) {
        return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
    }
    return [NSString stringWithFormat:@"%.2f GB", (double)bytes / (1024.0 * 1024.0 * 1024.0)];
}

static void k93_diagQueryRSS(uint64_t *outCurrent, uint64_t *outPeak) {
    uint64_t cur = 0;
    uint64_t peak = 0;

    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        cur = (uint64_t)info.resident_size;
        peak = (uint64_t)info.resident_size_max;
    }

    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
        uint64_t rPeak = (uint64_t)ru.ru_maxrss;
        if (rPeak > peak) {
            peak = rPeak;
        }
    }

    if (outCurrent) *outCurrent = cur;
    if (outPeak) *outPeak = peak;
}

@interface K93DiagnosticsViewController ()
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, strong) K93CacheStats *stats;
@property (nonatomic, assign) uint64_t currentRSS;
@property (nonatomic, assign) uint64_t peakRSS;
@property (nonatomic, copy) NSString *tlsStatus;
@property (nonatomic, copy) NSString *djvuStatus;
@property (nonatomic, assign) NSInteger schemaVersion;
@property (nonatomic, copy, nullable) NSString *statusBannerText;
@end

@implementation K93DiagnosticsViewController

- (instancetype)initWithTheme:(nullable K93Theme *)theme {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _theme = theme ?: [K93Theme currentGlobalTheme];
        self.title = @"About & Diagnostics";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(dismissSelf)];

    [self applyThemeStyling];
    [self buildHeaderView];
    [self refreshMetrics];
}

- (void)applyThemeStyling {
    UIColor *bg = self.theme.libraryBackgroundColor;
    self.view.backgroundColor = bg;
    self.tableView.backgroundColor = bg;
    self.tableView.separatorColor = self.theme.borderColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = self.theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = self.theme.libraryCardColor;
        bar.tintColor = self.theme.accentColor;
        bar.titleTextAttributes = @{ NSForegroundColorAttributeName: self.theme.textColor };
    }
}

- (void)buildHeaderView {
    NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if (![version isKindOfClass:[NSString class]] || version.length == 0) {
        version = @"0.4.0";
    }

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 500.0, 96.0)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    header.backgroundColor = [UIColor clearColor];

    /* Minimal book emblem */
    UIView *badge = [[UIView alloc] initWithFrame:CGRectMake(20.0, 20.0, 52.0, 56.0)];
    badge.backgroundColor = self.theme.accentColor;
    badge.layer.cornerRadius = 10.0;
    badge.layer.shadowColor = [UIColor blackColor].CGColor;
    badge.layer.shadowOpacity = self.theme.isDark ? 0.35f : 0.16f;
    badge.layer.shadowOffset = CGSizeMake(0.0, 2.0);
    badge.layer.shadowRadius = 4.0;
    badge.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:badge.bounds cornerRadius:10.0].CGPath;
    [header addSubview:badge];

    UILabel *monogram = [[UILabel alloc] initWithFrame:badge.bounds];
    monogram.text = @"K93";
    monogram.font = [UIFont fontWithName:@"Georgia-Bold" size:18.0] ?: [UIFont boldSystemFontOfSize:18.0];
    monogram.textColor = [UIColor whiteColor];
    monogram.textAlignment = NSTextAlignmentCenter;
    [badge addSubview:monogram];

    CGFloat textX = 86.0;
    UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(textX, 22.0, 394.0, 26.0)];
    titleLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    titleLbl.font = [UIFont fontWithName:@"Georgia-Bold" size:20.0] ?: [UIFont boldSystemFontOfSize:20.0];
    titleLbl.textColor = self.theme.textColor;
    titleLbl.text = [NSString stringWithFormat:@"K93Reader v%@", version];
    [header addSubview:titleLbl];

    UIDevice *dev = [UIDevice currentDevice];
    UILabel *subLbl = [[UILabel alloc] initWithFrame:CGRectMake(textX, 50.0, 394.0, 22.0)];
    subLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    subLbl.font = [UIFont systemFontOfSize:13.0];
    subLbl.textColor = self.theme.secondaryTextColor;
    subLbl.text = [NSString stringWithFormat:@"Native UIKit/CoreText - %@ %@ - Theme: %@",
                   dev.model ?: @"iPad", dev.systemVersion ?: @"8.4.1", self.theme.displayName ?: @"Day"];
    [header addSubview:subLbl];

    self.tableView.tableHeaderView = header;
}

- (void)refreshMetrics {
    K93LibraryManager *mgr = [K93LibraryManager sharedManager];
    self.stats = [mgr cacheStats];
    self.schemaVersion = mgr.database.schemaVersion;

    uint64_t cur = 0, peak = 0;
    k93_diagQueryRSS(&cur, &peak);
    self.currentRSS = cur;
    self.peakRSS = peak;

    NSString *tlsDesc = [K93HTTPClient tlsBackendDescription] ?: @"Unknown";
    if ([K93HTTPClient hasEmbeddedTLS]) {
        NSString *tlsDetail = nil;
        BOOL ok = [K93HTTPClient verifyEmbeddedTLSContext:&tlsDetail];
        self.tlsStatus = ok
            ? [NSString stringWithFormat:@"%@ (Verified)", tlsDesc]
            : [NSString stringWithFormat:@"%@ (Init Error)", tlsDesc];
    } else {
        self.tlsStatus = [NSString stringWithFormat:@"%@ (System)", tlsDesc];
    }

#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
    self.djvuStatus = @"DjVuLibre (Active)";
#else
    self.djvuStatus = @"Not Compiled";
#endif

    [self.tableView reloadData];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)clearCachesAction {
    [[K93LibraryManager sharedManager] clearAllCaches];
    [[K93BookCoverGenerator sharedGenerator] clearCache];
    self.statusBannerText = @"Thumbnail & pagination caches cleared.";
    [self refreshMetrics];
    if (self.onCachesCleared) {
        self.onCachesCleared();
    }
}

#pragma mark - Author URL Actions

- (void)presentURLOptionsForTitle:(NSString *)title
                        urlString:(NSString *)urlString
                       sourceRect:(CGRect)sourceRect
                       sourceView:(UIView *)sourceView {
    UIAlertController *sheet =
        [UIAlertController alertControllerWithTitle:title
                                            message:urlString
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Open in Safari"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        NSURL *url = [NSURL URLWithString:urlString];
        if (url) {
            [[UIApplication sharedApplication] openURL:url];
        }
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Copy URL"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [UIPasteboard generalPasteboard].string = urlString;
        weakSelf.statusBannerText = [NSString stringWithFormat:@"Copied %@", urlString];
        [weakSelf.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    sheet.popoverPresentationController.sourceView = sourceView ?: self.tableView;
    sheet.popoverPresentationController.sourceRect = sourceRect;
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 4;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return 4;
    if (section == 1) return 4;
    if (section == 2) return 3;
    return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return @"Library & Caches";
    if (section == 1) return @"Memory & Native Engines";
    if (section == 2) return @"Maintenance";
    return @"Author";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    if (section == 2 && self.statusBannerText.length > 0) {
        return self.statusBannerText;
    }
    if (section == 1) {
        return @"RSS measured live via mach_task_basic_info & getrusage. Target ceiling: < 28 MB on 512 MB iPad 2.";
    }
    if (section == 3) {
        return @"Tap a link above to open in Safari or copy the URL.";
    }
    return nil;
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        ((UITableViewHeaderFooterView *)view).textLabel.textColor = self.theme.secondaryTextColor;
    }
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        ((UITableViewHeaderFooterView *)view).textLabel.textColor = self.theme.secondaryTextColor;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section < 2) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagKVCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"DiagKVCell"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.backgroundColor = self.theme.libraryCardColor;
        cell.textLabel.font = [UIFont systemFontOfSize:14.5];
        cell.textLabel.textColor = self.theme.textColor;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:14.0];
        cell.detailTextLabel.textColor = self.theme.secondaryTextColor;

        if (indexPath.section == 0) {
            switch (indexPath.row) {
                case 0:
                    cell.textLabel.text = @"Books in Library";
                    cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld", (long)self.stats.bookCount];
                    break;
                case 1:
                    cell.textLabel.text = @"Library Total Size";
                    cell.detailTextLabel.text = k93_diagFormatBytes(self.stats.libraryTotalBytes);
                    break;
                case 2:
                    cell.textLabel.text = @"Cached Cover Thumbnails";
                    cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld (%@)",
                                                 (long)self.stats.coverDiskFileCount,
                                                 k93_diagFormatBytes(self.stats.coverDiskBytes)];
                    break;
                default:
                    cell.textLabel.text = [NSString stringWithFormat:@"SQLite v%ld Chapter Cache", (long)self.schemaVersion];
                    cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld entries",
                                                 (long)self.stats.chapterCacheEntryCount];
                    break;
            }
        } else {
            switch (indexPath.row) {
                case 0:
                    cell.textLabel.text = @"Current Memory (RSS)";
                    cell.detailTextLabel.text = k93_diagFormatBytes((int64_t)self.currentRSS);
                    break;
                case 1:
                    cell.textLabel.text = @"Peak Memory (RSS)";
                    cell.detailTextLabel.text = k93_diagFormatBytes((int64_t)self.peakRSS);
                    break;
                case 2:
                    cell.textLabel.text = @"TLS / HTTPS Backend";
                    cell.detailTextLabel.text = self.tlsStatus ?: @"-";
                    break;
                default:
                    cell.textLabel.text = @"DjVu Rendering Engine";
                    cell.detailTextLabel.text = self.djvuStatus ?: @"-";
                    break;
            }
        }
        return cell;
    }

    if (indexPath.section == 3) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagAuthorCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"DiagAuthorCell"];
        }
        cell.backgroundColor = self.theme.libraryCardColor;
        cell.textLabel.font = [UIFont systemFontOfSize:14.5];
        cell.textLabel.textColor = self.theme.textColor;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:13.5];

        if (indexPath.row == 0) {
            cell.textLabel.text = @"Author";
            cell.detailTextLabel.text = @"olekkut";
            cell.detailTextLabel.textColor = self.theme.secondaryTextColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.accessoryType = UITableViewCellAccessoryNone;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"GitHub Profile";
            cell.detailTextLabel.text = @"https://github.com/olekkut";
            cell.detailTextLabel.textColor = self.theme.accentColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cell.textLabel.text = @"Repository";
            cell.detailTextLabel.text = @"https://github.com/olekkut/k93-reader";
            cell.detailTextLabel.textColor = self.theme.accentColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagActionCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"DiagActionCell"];
    }
    cell.backgroundColor = self.theme.libraryCardColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15.5];
    if (indexPath.row == 0) {
        cell.textLabel.text = @"Modules & Extensions";
        cell.textLabel.textColor = self.theme.textColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if (indexPath.row == 1) {
        cell.textLabel.text = @"Clear Thumbnail & Pagination Cache";
        cell.textLabel.textColor = [UIColor colorWithRed:0.84 green:0.22 blue:0.20 alpha:1.0];
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        cell.textLabel.text = @"Refresh Live Diagnostics";
        cell.textLabel.textColor = self.theme.accentColor;
        cell.accessoryType = UITableViewCellAccessoryNone;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            if (self.onOpenModules) {
                self.onOpenModules();
            } else {
                K93ModulesViewController *modVC = [[K93ModulesViewController alloc] initWithTheme:self.theme];
                if (self.navigationController) {
                    [self.navigationController pushViewController:modVC animated:YES];
                } else {
                    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:modVC];
                    nav.modalPresentationStyle = UIModalPresentationFormSheet;
                    [self presentViewController:nav animated:YES completion:nil];
                }
            }
        } else if (indexPath.row == 1) {
            [self clearCachesAction];
        } else {
            self.statusBannerText = @"Metrics refreshed.";
            [self refreshMetrics];
        }
    } else if (indexPath.section == 3) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        CGRect rect = cell ? cell.bounds : CGRectMake(tableView.bounds.size.width * 0.5, 22.0, 1.0, 1.0);
        if (indexPath.row == 1) {
            [self presentURLOptionsForTitle:@"GitHub Profile (olekkut)"
                                  urlString:@"https://github.com/olekkut"
                                 sourceRect:rect
                                 sourceView:(cell ?: tableView)];
        } else if (indexPath.row == 2) {
            [self presentURLOptionsForTitle:@"K93Reader Repository"
                                  urlString:@"https://github.com/olekkut/k93-reader"
                                 sourceRect:rect
                                 sourceView:(cell ?: tableView)];
        }
    }
}

@end
