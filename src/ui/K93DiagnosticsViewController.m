#import "K93DiagnosticsViewController.h"
#import "K93ModulesViewController.h"
#import "K93StorageInspectorViewController.h"
#import "K93ModalDismissHelper.h"
#import "K93OverlayViewController.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93StarDictManager.h"
#import "K93HTTPClient.h"
#import "K93BookCoverGenerator.h"
#import "K93ReaderTelemetry.h"
#import "K93WiFiServer.h"
#import "ui/K93TelemetryInspectorViewController.h"

#import <mach/mach.h>
#import <sys/resource.h>

typedef NS_ENUM(NSInteger, K93DiagSection) {
    K93DiagSectionReadingStats = 0,
    K93DiagSectionLibrary      = 1,
    K93DiagSectionEngines      = 2,
    K93DiagSectionTLSCerts     = 3,
    K93DiagSectionMaintenance  = 4,
    K93DiagSectionAuthor       = 5,
    K93DiagSectionCount        = 6
};

static UIImage *k93_editorialBookEmblemImage(CGFloat size) {
    CGSize sz = CGSizeMake(size, size);
    UIGraphicsBeginImageContextWithOptions(sz, YES, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) {
        UIGraphicsEndImageContext();
        return [[UIImage alloc] init];
    }

    /* Matte archival slate backdrop matching custom iOS app icon */
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    NSArray *colors = @[
        (__bridge id)[UIColor colorWithRed:37.0/255.0 green:58.0/255.0 blue:79.0/255.0 alpha:1.0].CGColor,
        (__bridge id)[UIColor colorWithRed:24.0/255.0 green:39.0/255.0 blue:56.0/255.0 alpha:1.0].CGColor
    ];
    CGFloat locs[2] = { 0.0, 1.0 };
    CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locs);
    CGContextDrawLinearGradient(ctx, grad, CGPointMake(0.0, 0.0), CGPointMake(0.0, size), 0);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);

    /* Subtle editorial inset frame */
    CGRect insetRect = CGRectInset(CGRectMake(0.0, 0.0, size, size), size * 0.075, size * 0.075);
    UIBezierPath *frame = [UIBezierPath bezierPathWithRoundedRect:insetRect cornerRadius:size * 0.08];
    frame.lineWidth = MAX(1.0, size * 0.016);
    [[UIColor colorWithRed:178.0/255.0 green:202.0/255.0 blue:224.0/255.0 alpha:0.24] setStroke];
    [frame stroke];

    /* Hardcover base slab */
    CGRect coverRect = CGRectMake(size * 0.145, size * 0.305, size * 0.71, size * 0.465);
    [[UIColor colorWithRed:52.0/255.0 green:74.0/255.0 blue:98.0/255.0 alpha:1.0] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:coverRect cornerRadius:size * 0.045] fill];

    /* Warm paper page block edge */
    CGRect blockRect = CGRectMake(size * 0.175, size * 0.285, size * 0.65, size * 0.455);
    [[UIColor colorWithRed:221.0/255.0 green:211.0/255.0 blue:192.0/255.0 alpha:1.0] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:blockRect cornerRadius:size * 0.03] fill];

    /* Left & right gently arched warm archival paper pages */
    CGFloat midX = size * 0.50;
    CGFloat leftX = size * 0.195;
    CGFloat rightX = size * 0.805;
    CGFloat topY = size * 0.275;
    CGFloat botY = size * 0.705;
    CGFloat dip = size * 0.035;

    UIBezierPath *leftPage = [UIBezierPath bezierPath];
    [leftPage moveToPoint:CGPointMake(leftX, topY)];
    [leftPage addQuadCurveToPoint:CGPointMake(midX, topY + dip)
                     controlPoint:CGPointMake(size * 0.36, topY - size * 0.025)];
    [leftPage addLineToPoint:CGPointMake(midX, botY + dip * 0.7)];
    [leftPage addQuadCurveToPoint:CGPointMake(leftX, botY)
                     controlPoint:CGPointMake(size * 0.36, botY - size * 0.015)];
    [leftPage closePath];
    [[UIColor colorWithRed:249.0/255.0 green:244.0/255.0 blue:233.0/255.0 alpha:1.0] setFill];
    [leftPage fill];

    UIBezierPath *rightPage = [UIBezierPath bezierPath];
    [rightPage moveToPoint:CGPointMake(midX, topY + dip)];
    [rightPage addQuadCurveToPoint:CGPointMake(rightX, topY)
                      controlPoint:CGPointMake(size * 0.64, topY - size * 0.025)];
    [rightPage addLineToPoint:CGPointMake(rightX, botY)];
    [rightPage addQuadCurveToPoint:CGPointMake(midX, botY + dip * 0.7)
                      controlPoint:CGPointMake(size * 0.64, botY - size * 0.015)];
    [rightPage closePath];
    [[UIColor colorWithRed:241.0/255.0 green:234.0/255.0 blue:220.0/255.0 alpha:1.0] setFill];
    [rightPage fill];

    /* Crisp center spine crease */
    [[UIColor colorWithRed:132.0/255.0 green:122.0/255.0 blue:108.0/255.0 alpha:0.65] setFill];
    CGContextFillRect(ctx, CGRectMake(midX - size * 0.008, topY + dip, size * 0.016, (botY - topY) - dip * 0.3));

    /* Minimal editorial ink bars on left & right pages */
    CGFloat barH = MAX(1.5, size * 0.024);
    [[UIColor colorWithRed:44.0/255.0 green:68.0/255.0 blue:94.0/255.0 alpha:0.90] setFill];
    CGContextFillRect(ctx, CGRectMake(size * 0.245, size * 0.365, size * 0.145, barH * 1.15));

    [[UIColor colorWithRed:102.0/255.0 green:112.0/255.0 blue:124.0/255.0 alpha:0.78] setFill];
    for (NSInteger i = 0; i < 4; i++) {
        CGFloat y = size * (0.435 + i * 0.056);
        CGFloat lw = size * ((i == 3) ? 0.14 : 0.195);
        CGContextFillRect(ctx, CGRectMake(size * 0.245, y, lw, barH));
    }
    for (NSInteger i = 0; i < 4; i++) {
        CGFloat y = size * (0.435 + i * 0.056);
        CGFloat rw = size * ((i == 3) ? 0.13 : 0.190);
        CGContextFillRect(ctx, CGRectMake(size * 0.560, y, rw, barH));
    }

    /* Terracotta geometric bookmark ribbon on right-of-spine */
    CGFloat rX = size * 0.545;
    CGFloat rW = size * 0.072;
    CGFloat rTop = size * 0.235;
    CGFloat rBot = size * 0.415;
    UIBezierPath *ribbon = [UIBezierPath bezierPath];
    [ribbon moveToPoint:CGPointMake(rX, rTop)];
    [ribbon addLineToPoint:CGPointMake(rX + rW, rTop)];
    [ribbon addLineToPoint:CGPointMake(rX + rW, rBot)];
    [ribbon addLineToPoint:CGPointMake(rX + rW * 0.5, rBot - rW * 0.45)];
    [ribbon addLineToPoint:CGPointMake(rX, rBot)];
    [ribbon closePath];
    [[UIColor colorWithRed:204.0/255.0 green:88.0/255.0 blue:62.0/255.0 alpha:1.0] setFill];
    [ribbon fill];

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img ?: [[UIImage alloc] init];
}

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

static NSString *k93_diagFormatReadingMinutes(double minutes, int64_t seconds) {
    if (seconds <= 0) return @"0 min";
    if (seconds < 60) return @"< 1 min";
    if (minutes < 60.0) {
        return [NSString stringWithFormat:@"%.0f min", minutes];
    }
    return [NSString stringWithFormat:@"%.1f hr", minutes / 60.0];
}

static NSString *k93_diagFormatUpdateDate(NSDate * _Nullable date) {
    if (!date) return @"Built-in Mozilla roots";
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        fmt.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
        fmt.dateFormat = @"yyyy-MM-dd HH:mm 'UTC'";
    });
    @synchronized(fmt) {
        return [fmt stringFromDate:date] ?: @"Updated";
    }
}

@interface K93DiagnosticsViewController ()
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, strong) K93CacheStats *stats;
@property (nonatomic, strong) K93ReadingStatsSummary *readingStats;
@property (nonatomic, strong) K93CABundleMetadata *caMetadata;
@property (nonatomic, assign) NSUInteger starDictCount;
@property (nonatomic, assign) NSUInteger starDictResidentBytes;
@property (nonatomic, assign) uint64_t currentRSS;
@property (nonatomic, assign) uint64_t peakRSS;
@property (nonatomic, copy) NSString *tlsStatus;
@property (nonatomic, copy) NSString *poolStatus;
@property (nonatomic, copy) NSString *telemetryStatus;
@property (nonatomic, copy) NSString *djvuStatus;
@property (nonatomic, assign) NSInteger schemaVersion;
@property (nonatomic, assign) BOOL updatingCARoots;
@property (nonatomic, copy, nullable) NSString *tlsBannerText;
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

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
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
        version = @"1.1.0";
    }

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 500.0, 96.0)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    header.backgroundColor = [UIColor clearColor];

    /* Crisp vector editorial open-book emblem matching custom app icon (0 shadows) */
    UIImageView *emblemView = [[UIImageView alloc] initWithFrame:CGRectMake(20.0, 20.0, 56.0, 56.0)];
    emblemView.image = k93_editorialBookEmblemImage(56.0);
    emblemView.opaque = YES;
    emblemView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
    emblemView.layer.borderColor = self.theme.borderColor.CGColor;
    [header addSubview:emblemView];

    CGFloat textX = 90.0;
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
    subLbl.text = [NSString stringWithFormat:@"Native UIKit/CoreText | %@ %@ | Theme: %@",
                   dev.model ?: @"iPad", dev.systemVersion ?: @"8.4.1", self.theme.displayName ?: @"Day"];
    [header addSubview:subLbl];

    self.tableView.tableHeaderView = header;
}

- (void)refreshMetrics {
    K93LibraryManager *mgr = [K93LibraryManager sharedManager];
    self.stats = [mgr cacheStats];
    self.readingStats = [mgr.database readingStatsSummary];
    self.schemaVersion = mgr.database.schemaVersion;
    self.caMetadata = [K93HTTPClient currentCABundleMetadata];

    K93StarDictManager *sdMgr = [K93StarDictManager sharedManager];
    self.starDictCount = [sdMgr dictionaryCount];
    self.starDictResidentBytes = [sdMgr totalResidentBytes];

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

    K93NetPoolStatistics *pool = [K93HTTPClient poolStatistics];
    if (pool) {
        self.poolStatus = [NSString stringWithFormat:@"%lu idle | %llu reuse | %llu TLS resumed",
                           (unsigned long)pool.idleConnections,
                           (unsigned long long)pool.poolHits,
                           (unsigned long long)pool.tlsSessionHits];
    } else {
        self.poolStatus = @"Keep-Alive Ready";
    }

    K93TelemetryPostmortemSummary tsum = [[K93ReaderTelemetry recorder] postmortemSummary];
    self.telemetryStatus = [NSString stringWithFormat:@"%llu events | %llu err | %u sessions",
                            (unsigned long long)tsum.total_events,
                            (unsigned long long)tsum.error_count,
                            (unsigned int)tsum.disk_session_count];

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

- (void)confirmResetAllReadingStats {
    __weak typeof(self) weakSelf = self;
    [K93ThemedAlertController presentConfirmFrom:self
                                           title:@"Reset All Reading Stats?"
                                         message:@"Clear all recorded reading time, daily history, and streaks? Your books, progress, bookmarks, and highlights are kept."
                                    confirmTitle:@"Reset Stats"
                                     destructive:YES
                                     cancelTitle:@"Cancel"
                                           theme:self.theme
                                       onConfirm:^{
        [[K93Database sharedDatabase] resetAllReadingStats];
        weakSelf.statusBannerText = @"All reading statistics reset.";
        [weakSelf refreshMetrics];
    }];
}

- (void)openTelemetryInspector {
    K93TelemetryInspectorViewController *vc =
        [[K93TelemetryInspectorViewController alloc] initWithRecorder:[K93ReaderTelemetry recorder]
                                                                theme:self.theme];
    /* Keep the inspector table strictly below the translucent UINavigationBar on iOS 8. */
    vc.edgesForExtendedLayout = UIRectEdgeNone;
    NSString *ip = [K93WiFiServer deviceWiFiIPAddress];
    if (ip.length > 0) {
        vc.lanEndpointHint = [NSString stringWithFormat:@"http://%@:8080/api/telemetry/latest", ip];
    } else {
        vc.lanEndpointHint = @"/api/telemetry/latest";
    }
    if (self.navigationController) {
        [self.navigationController pushViewController:vc animated:YES];
    } else {
        vc.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(dismissPresentedTelemetryModal)];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        [self presentViewController:nav animated:YES completion:nil];
    }
}

- (void)dismissPresentedTelemetryModal {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)openStorageInspector {
    K93StorageInspectorViewController *inspector = [[K93StorageInspectorViewController alloc] initWithTheme:self.theme];
    __weak typeof(self) weakSelf = self;
    inspector.onStorageChanged = ^{
        [weakSelf refreshMetrics];
        if (weakSelf.onCachesCleared) {
            weakSelf.onCachesCleared();
        }
    };
    if (self.navigationController) {
        [self.navigationController pushViewController:inspector animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:inspector];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        [self presentViewController:nav animated:YES completion:nil];
    }
}

#pragma mark - TLS Certificates & Future-Proofing Actions

- (void)updateMozillaCARootsAction {
    if (self.updatingCARoots) return;
    self.updatingCARoots = YES;
    self.tlsBannerText = @"Downloading & validating Mozilla CA roots...";
    [self.tableView reloadData];

    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] updateCABundleFromURL:nil
                                             completion:^(BOOL success, NSInteger certCount, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.updatingCARoots = NO;
        if (success) {
            strongSelf.tlsBannerText = [NSString stringWithFormat:@"Installed %ld verified Mozilla root CAs (active immediately).",
                                        (long)certCount];
            [strongSelf refreshMetrics];
        } else {
            NSString *msg = error.localizedDescription ?: @"Unable to download or validate CA bundle.";
            strongSelf.tlsBannerText = [NSString stringWithFormat:@"CA update failed: %@", msg];
            [strongSelf refreshMetrics];
            [K93ThemedAlertController presentNoticeFrom:strongSelf
                                                  title:@"CA Update Failed"
                                                message:msg
                                                okTitle:@"OK"
                                                  theme:strongSelf.theme
                                             completion:nil];
        }
    }];
}

- (void)confirmResetToBundledCAs {
    __weak typeof(self) weakSelf = self;
    [K93ThemedAlertController presentConfirmFrom:self
                                           title:@"Reset to Bundled CAs?"
                                         message:@"Remove updated cacert.pem and custom *.pem certificates in .certs/ and restore the compiled-in Mozilla root bundle?"
                                    confirmTitle:@"Reset to Bundled"
                                     destructive:YES
                                     cancelTitle:@"Cancel"
                                           theme:self.theme
                                       onConfirm:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSError *err = nil;
        if ([K93HTTPClient resetToBundledCABundleIncludingExtras:YES error:&err]) {
            strongSelf.tlsBannerText = @"Restored bundled Mozilla CA roots (active immediately).";
        } else {
            strongSelf.tlsBannerText = err.localizedDescription ?: @"Failed to reset CA bundle.";
        }
        [strongSelf refreshMetrics];
    }];
}

- (void)promptEditEndpointRow:(NSInteger)row {
    NSString *title = @"Edit Endpoint";
    NSString *message = @"Leave blank to restore the built-in default.";
    NSString *placeholder = @"";
    NSString *initial = @"";
    BOOL requireURLScheme = YES;

    if (row == 4) {
        title = @"WikDict Index URL";
        placeholder = @"https://download.wikdict.com/dictionaries/stardict/";
        initial = [K93HTTPClient wikDictIndexURL];
    } else if (row == 5) {
        title = @"Wiktionary Host";
        placeholder = @"wiktionary.org";
        initial = [K93HTTPClient wiktionaryHost];
        requireURLScheme = NO;
    } else {
        title = @"Default kosync URL";
        placeholder = @"https://sync.koreader.rocks";
        initial = [K93HTTPClient defaultKoSyncURL];
    }

    __weak typeof(self) weakSelf = self;
    [K93ThemedPromptController presentPromptFrom:self
                                           title:title
                                         message:message
                                     placeholder:placeholder
                                     initialText:initial
                                    keyboardType:UIKeyboardTypeURL
                                    confirmTitle:@"Save"
                                           theme:self.theme
                                        onSubmit:^(NSString *value) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *trimmed = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (requireURLScheme && trimmed.length > 0) {
            NSURL *u = [NSURL URLWithString:trimmed];
            NSString *scheme = u.scheme.lowercaseString;
            if (!u || (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) || u.host.length == 0) {
                [K93ThemedAlertController presentNoticeFrom:strongSelf
                                                      title:@"Invalid URL"
                                                    message:@"Enter a valid http:// or https:// URL, or leave blank to restore the default."
                                                    okTitle:@"OK"
                                                      theme:strongSelf.theme
                                                 completion:nil];
                return;
            }
        }
        if (row == 4) {
            [K93HTTPClient setWikDictIndexURL:trimmed];
            strongSelf.tlsBannerText = @"Updated WikDict index URL.";
        } else if (row == 5) {
            [K93HTTPClient setWiktionaryHost:trimmed];
            strongSelf.tlsBannerText = @"Updated Wiktionary host.";
        } else {
            [K93HTTPClient setDefaultKoSyncURL:trimmed];
            strongSelf.tlsBannerText = @"Updated default kosync URL.";
        }
        [strongSelf.tableView reloadData];
    }];
}

#pragma mark - Author URL Actions

- (void)presentURLOptionsForTitle:(NSString *)title
                        urlString:(NSString *)urlString
                       sourceRect:(CGRect)sourceRect
                       sourceView:(UIView *)sourceView {
    __weak typeof(self) weakSelf = self;
    K93MenuAction *openAct = [K93MenuAction actionWithTitle:@"Open in Safari"
                                                      style:K93MenuActionStyleDefault
                                                    handler:^{
        NSURL *url = [NSURL URLWithString:urlString];
        if (url) {
            [[UIApplication sharedApplication] openURL:url];
        }
    }];
    K93MenuAction *copyAct = [K93MenuAction actionWithTitle:@"Copy URL"
                                                      style:K93MenuActionStyleDefault
                                                    handler:^{
        [UIPasteboard generalPasteboard].string = urlString;
        weakSelf.statusBannerText = [NSString stringWithFormat:@"Copied %@", urlString];
        [weakSelf.tableView reloadData];
    }];
    K93MenuAction *cancelAct = [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil];
    [K93ThemedMenuController presentMenuFrom:self
                                       title:title
                                     message:urlString
                                     actions:@[openAct, copyAct, cancelAct]
                                  sourceView:(sourceView ?: self.tableView)
                                  sourceRect:sourceRect
                                       theme:self.theme];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return K93DiagSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch (section) {
        case K93DiagSectionReadingStats: return 5; /* Reading Stats + Reset All Reading Stats */
        case K93DiagSectionLibrary:      return 4; /* Library & Caches */
        case K93DiagSectionEngines:      return 6; /* Memory, TLS, Keep-Alive Pool, DjVu, StarDict */
        case K93DiagSectionTLSCerts:     return 7; /* CA source, date, update, reset, 3 editable endpoints */
        case K93DiagSectionMaintenance:  return 4; /* Flight Recorder + Maintenance */
        default:                         return 3; /* Author */
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch (section) {
        case K93DiagSectionReadingStats: return @"Reading Stats";
        case K93DiagSectionLibrary:      return @"Library & Caches";
        case K93DiagSectionEngines:      return @"Memory & Native Engines";
        case K93DiagSectionTLSCerts:     return @"TLS Certificates & Future-Proofing";
        case K93DiagSectionMaintenance:  return @"Maintenance";
        default:                         return @"Author";
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    if (section == K93DiagSectionReadingStats) {
        return @"Stored locally on device. Single-page dwell capped at 120s.";
    }
    if (section == K93DiagSectionEngines) {
        return @"RSS measured live via mach_task_basic_info & getrusage. Target ceiling: < 30 MB on 512 MB iPad 2.";
    }
    if (section == K93DiagSectionTLSCerts) {
        if (self.tlsBannerText.length > 0) {
            return self.tlsBannerText;
        }
        return @"Drop custom *.pem certificates in Documents/K93Reader/.certs/ or tap Update to refresh Mozilla roots without restarting.";
    }
    if (section == K93DiagSectionMaintenance && self.statusBannerText.length > 0) {
        return self.statusBannerText;
    }
    if (section == K93DiagSectionAuthor) {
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
    if (indexPath.section == K93DiagSectionReadingStats && indexPath.row == 4) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagActionCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"DiagActionCell"];
        }
        cell.backgroundColor = self.theme.libraryCardColor;
        cell.textLabel.font = [UIFont systemFontOfSize:15.0];
        cell.textLabel.text = @"Reset All Reading Stats";
        cell.textLabel.textColor = [UIColor colorWithRed:0.84 green:0.22 blue:0.20 alpha:1.0];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }

    if (indexPath.section == K93DiagSectionTLSCerts) {
        if (indexPath.row == 2 || indexPath.row == 3) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagActionCell"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"DiagActionCell"];
            }
            cell.backgroundColor = self.theme.libraryCardColor;
            cell.textLabel.font = [UIFont systemFontOfSize:15.5];
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            if (indexPath.row == 2) {
                cell.textLabel.text = self.updatingCARoots ? @"Updating Mozilla CA Roots..." : @"Update Mozilla CA Roots";
                cell.textLabel.textColor = self.updatingCARoots ? self.theme.secondaryTextColor : self.theme.accentColor;
            } else {
                BOOL canReset = (self.caMetadata.hasUserBundle || self.caMetadata.extraCertCount > 0);
                cell.textLabel.text = @"Reset to Bundled CAs";
                cell.textLabel.textColor = canReset
                    ? [UIColor colorWithRed:0.84 green:0.22 blue:0.20 alpha:1.0]
                    : self.theme.secondaryTextColor;
            }
            return cell;
        }

        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagKVCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"DiagKVCell"];
        }
        cell.backgroundColor = self.theme.libraryCardColor;
        cell.textLabel.font = [UIFont systemFontOfSize:14.5];
        cell.textLabel.textColor = self.theme.textColor;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:13.5];
        cell.detailTextLabel.textColor = self.theme.secondaryTextColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;

        if (indexPath.row == 0) {
            K93CABundleMetadata *meta = self.caMetadata ?: [K93HTTPClient currentCABundleMetadata];
            cell.textLabel.text = @"CA Root Source";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ (%ld CAs)",
                                         meta.sourceDisplayName ?: @"Bundled", (long)meta.certCount];
        } else if (indexPath.row == 1) {
            K93CABundleMetadata *meta = self.caMetadata ?: [K93HTTPClient currentCABundleMetadata];
            cell.textLabel.text = @"Last Updated";
            cell.detailTextLabel.text = k93_diagFormatUpdateDate(meta.lastUpdatedDate);
        } else if (indexPath.row == 4) {
            cell.textLabel.text = @"WikDict Index URL";
            cell.detailTextLabel.text = [K93HTTPClient wikDictIndexURL];
            cell.detailTextLabel.textColor = self.theme.accentColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (indexPath.row == 5) {
            cell.textLabel.text = @"Wiktionary Host";
            cell.detailTextLabel.text = [K93HTTPClient wiktionaryHost];
            cell.detailTextLabel.textColor = self.theme.accentColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cell.textLabel.text = @"Default kosync URL";
            cell.detailTextLabel.text = [K93HTTPClient defaultKoSyncURL];
            cell.detailTextLabel.textColor = self.theme.accentColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return cell;
    }

    if (indexPath.section < K93DiagSectionTLSCerts) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagKVCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"DiagKVCell"];
        }
        cell.backgroundColor = self.theme.libraryCardColor;
        cell.textLabel.font = [UIFont systemFontOfSize:14.5];
        cell.textLabel.textColor = self.theme.textColor;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:14.0];
        cell.detailTextLabel.textColor = self.theme.secondaryTextColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;

        if (indexPath.section == K93DiagSectionReadingStats) {
            K93ReadingStatsSummary *rs = self.readingStats;
            switch (indexPath.row) {
                case 0:
                    cell.textLabel.text = @"Today";
                    cell.detailTextLabel.text = k93_diagFormatReadingMinutes(rs.todayMinutes, rs.todaySeconds);
                    break;
                case 1:
                    cell.textLabel.text = @"Last 7 Days";
                    cell.detailTextLabel.text = k93_diagFormatReadingMinutes(rs.last7DaysMinutes, rs.last7DaysSeconds);
                    break;
                case 2:
                    cell.textLabel.text = @"Reading Streak";
                    if (rs.longestStreakDays > rs.currentStreakDays) {
                        cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld d (best %ld d)",
                                                     (long)rs.currentStreakDays,
                                                     (long)rs.longestStreakDays];
                    } else {
                        cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld %@",
                                                     (long)rs.currentStreakDays,
                                                     (rs.currentStreakDays == 1) ? @"day" : @"days"];
                    }
                    break;
                default:
                    cell.textLabel.text = @"Total Hours";
                    if (rs.booksFinished > 0) {
                        cell.detailTextLabel.text = [NSString stringWithFormat:@"%.1f hr (%ld finished)",
                                                     rs.totalMinutes / 60.0,
                                                     (long)rs.booksFinished];
                    } else {
                        cell.detailTextLabel.text = [NSString stringWithFormat:@"%.1f hr", rs.totalMinutes / 60.0];
                    }
                    break;
            }
        } else if (indexPath.section == K93DiagSectionLibrary) {
            switch (indexPath.row) {
                case 0:
                    cell.textLabel.text = @"Books in Library";
                    cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld", (long)self.stats.bookCount];
                    break;
                case 1:
                    cell.textLabel.text = @"Library Total Size";
                    cell.detailTextLabel.text = k93_diagFormatBytes(self.stats.libraryTotalBytes);
                    cell.detailTextLabel.textColor = self.theme.accentColor;
                    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
                    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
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
                case 3:
                    cell.textLabel.text = @"HTTP Keep-Alive / TLS Pool";
                    cell.detailTextLabel.text = self.poolStatus ?: @"-";
                    break;
                case 4:
                    cell.textLabel.text = @"DjVu Rendering Engine";
                    cell.detailTextLabel.text = self.djvuStatus ?: @"-";
                    break;
                default:
                    cell.textLabel.text = @"Offline StarDict";
                    cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu %@ (%@ RAM)",
                                                 (unsigned long)self.starDictCount,
                                                 (self.starDictCount == 1) ? @"dict" : @"dicts",
                                                 k93_diagFormatBytes((int64_t)self.starDictResidentBytes)];
                    break;
            }
        }
        return cell;
    }

    if (indexPath.section == K93DiagSectionAuthor) {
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

    /* Maintenance */
    if (indexPath.row == 0) {
        UITableViewCell *tCell = [tableView dequeueReusableCellWithIdentifier:@"DiagKVCell"];
        if (!tCell) {
            tCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"DiagKVCell"];
        }
        tCell.backgroundColor = self.theme.libraryCardColor;
        tCell.textLabel.font = [UIFont systemFontOfSize:15.5];
        tCell.textLabel.text = @"Flight Recorder & Telemetry";
        tCell.textLabel.textColor = self.theme.accentColor;
        tCell.detailTextLabel.font = [UIFont systemFontOfSize:13.0];
        tCell.detailTextLabel.text = self.telemetryStatus ?: @"Active";
        tCell.detailTextLabel.textColor = self.theme.secondaryTextColor;
        tCell.selectionStyle = UITableViewCellSelectionStyleDefault;
        tCell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return tCell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DiagActionCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"DiagActionCell"];
    }
    cell.backgroundColor = self.theme.libraryCardColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15.5];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.row == 1) {
        cell.textLabel.text = @"Modules & Extensions";
        cell.textLabel.textColor = self.theme.textColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if (indexPath.row == 2) {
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
    if (indexPath.section == K93DiagSectionReadingStats && indexPath.row == 4) {
        [self confirmResetAllReadingStats];
        return;
    }
    if (indexPath.section == K93DiagSectionLibrary && indexPath.row == 1) {
        [self openStorageInspector];
        return;
    }
    if (indexPath.section == K93DiagSectionTLSCerts) {
        if (indexPath.row == 2) {
            [self updateMozillaCARootsAction];
        } else if (indexPath.row == 3) {
            if (self.caMetadata.hasUserBundle || self.caMetadata.extraCertCount > 0) {
                [self confirmResetToBundledCAs];
            }
        } else if (indexPath.row >= 4 && indexPath.row <= 6) {
            [self promptEditEndpointRow:indexPath.row];
        }
        return;
    }
    if (indexPath.section == K93DiagSectionMaintenance) {
        if (indexPath.row == 0) {
            [self openTelemetryInspector];
        } else if (indexPath.row == 1) {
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
        } else if (indexPath.row == 2) {
            [self clearCachesAction];
        } else {
            self.statusBannerText = @"Metrics refreshed.";
            [self refreshMetrics];
        }
    } else if (indexPath.section == K93DiagSectionAuthor) {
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
