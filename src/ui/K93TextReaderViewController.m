#import "K93TextReaderViewController.h"
#import "K93EPUBParser.h"
#import "K93FB2Parser.h"
#import "K93MOBIParser.h"
#import "K93RTFParser.h"
#import "K93HTMLParser.h"
#import "K93DOCXParser.h"
#import "K93MarkupParser.h"
#import "K93CoreTextPaginator.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93ReaderChrome.h"
#import "K93SettingsPanel.h"
#import "K93TOCBookmarksViewController.h"
#import "K93KoSyncClient.h"

#pragma mark - Native CoreText Page Canvas

@interface K93TextPageView : UIView
@property (nonatomic, strong, nullable) K93CoreTextPaginator *paginator;
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, copy) NSArray<K93Highlight *> *highlights;
@property (nonatomic, strong) UIColor *pageBackgroundColor;
@end

@implementation K93TextPageView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        self.contentMode = UIViewContentModeRedraw;
        _pageBackgroundColor = [UIColor whiteColor];
        _highlights = @[];
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    [self.pageBackgroundColor setFill];
    CGContextFillRect(ctx, rect);

    if (self.paginator && self.paginator.totalPageCount > 0) {
        [self.paginator drawPageAtIndex:self.pageIndex
                              inContext:ctx
                                 bounds:self.bounds
                             highlights:self.highlights];
    }
}

@end

#pragma mark - K93TextReaderViewController

@interface K93TextReaderViewController () <K93ReaderChromeDelegate>
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, strong, nullable) K93TextDocument *document;
@property (nonatomic, strong, nullable) K93CoreTextPaginator *paginator;
@property (nonatomic, strong) K93TextPageView *pageView;
@property (nonatomic, strong) UILabel *loadingLabel;
@property (nonatomic, strong) K93ReaderChrome *chrome;
@property (nonatomic, strong) NSArray<K93Highlight *> *bookHighlights;
@property (nonatomic, assign) NSInteger currentPageIndex;
@property (nonatomic, assign) NSInteger anchorCharOffset;
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, assign) BOOL documentLoaded;
@end

@implementation K93TextReaderViewController

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _book = [book copy];
        _anchorCharOffset = MAX(0, book.charOffset);
        _currentPageIndex = MAX(0, book.currentPage);
        _bookHighlights = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.settings = [[K93Database sharedDatabase] settingsForBookId:self.book.bookId];
    if (!self.settings) {
        self.settings = [K93BookSettings defaultSettingsForBookId:self.book.bookId];
    }
    self.bookHighlights = [[K93Database sharedDatabase] highlightsForBookId:self.book.bookId] ?: @[];

    self.pageView = [[K93TextPageView alloc] initWithFrame:self.view.bounds];
    [self.view addSubview:self.pageView];

    self.loadingLabel = [[UILabel alloc] initWithFrame:self.view.bounds];
    self.loadingLabel.text = @"Opening book...";
    self.loadingLabel.textAlignment = NSTextAlignmentCenter;
    self.loadingLabel.font = [UIFont systemFontOfSize:16.0];
    [self.view addSubview:self.loadingLabel];

    self.chrome = [[K93ReaderChrome alloc] init];
    self.chrome.delegate = self;
    self.chrome.footerVisible = self.settings.showFooter;
    self.chrome.showHighlightButton = YES;
    [self.chrome attachToView:self.view];
    [self.chrome setBookTitle:(self.book.title.length > 0 ? self.book.title : self.book.fileName)];

    [self applyThemeColors];
    [self loadDocumentAsync];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self persistProgress];
}

- (void)dealloc {
    [self.chrome detach];
    [self.paginator clearCaches];
}

- (BOOL)prefersStatusBarHidden {
    return !self.chrome.isHUDVisible;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return [K93Theme themeForMode:self.settings.themeMode].statusBarStyle;
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [self.paginator clearCaches];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat footerH = self.settings.showFooter ? 24.0 : 0.0;
    CGRect pageFrame = CGRectMake(0.0, 0.0, CGRectGetWidth(bounds), MAX(120.0, CGRectGetHeight(bounds) - footerH));
    self.pageView.frame = pageFrame;
    self.loadingLabel.frame = pageFrame;
    [self.chrome layoutInBounds:bounds];

    if (self.documentLoaded && !CGSizeEqualToSize(self.lastViewportSize, pageFrame.size)) {
        self.lastViewportSize = pageFrame.size;
        [self reflowPreservingPosition];
    }
}

- (void)applyThemeColors {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.backgroundColor;
    self.pageView.pageBackgroundColor = theme.backgroundColor;
    self.pageView.backgroundColor = theme.backgroundColor;
    self.loadingLabel.textColor = theme.secondaryTextColor;
    [self.chrome applyTheme:theme];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)loadDocumentAsync {
    NSString *path = self.book.filePath;
    K93BookFormat format = self.book.format;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @autoreleasepool {
            NSError *err = nil;
            K93TextDocument *doc = nil;
            if (format == K93BookFormatEPUB) {
                doc = [K93EPUBParser parseEPUBAtPath:path error:&err];
            } else if (format == K93BookFormatFB2) {
                doc = [K93FB2Parser parseFB2AtPath:path error:&err];
            } else if (format == K93BookFormatMOBI) {
                doc = [K93MOBIParser parseMOBIAtPath:path error:&err];
            } else if (format == K93BookFormatRTF) {
                doc = [K93RTFParser parseRTFAtPath:path error:&err];
            } else if (format == K93BookFormatHTML) {
                doc = [K93HTMLParser parseHTMLAtPath:path error:&err];
            } else if (format == K93BookFormatDOCX) {
                doc = [K93DOCXParser parseDOCXAtPath:path error:&err];
            } else if (format == K93BookFormatMD) {
                doc = [K93MarkupParser parseMarkdownAtPath:path error:&err];
            } else {
                doc = [K93MarkupParser parsePlainTextAtPath:path error:&err];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (!s) return;
                if (!doc) {
                    s.loadingLabel.text = err.localizedDescription ?: @"Unable to parse document.";
                    return;
                }
                s.document = doc;
                s.paginator = [[K93CoreTextPaginator alloc] initWithDocument:doc];
                s.pageView.paginator = s.paginator;
                s.documentLoaded = YES;
                s.loadingLabel.hidden = YES;
                if (doc.title.length > 0) {
                    [s.chrome setBookTitle:doc.title];
                }
                s.lastViewportSize = s.pageView.bounds.size;
                [s reflowPreservingPosition];
            });
        }
    });
}

- (void)reflowPreservingPosition {
    if (!self.paginator) return;
    CGSize vp = self.pageView.bounds.size;
    if (vp.width < 40.0 || vp.height < 40.0) return;

    if (self.paginator.totalPageCount > 0) {
        self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:self.currentPageIndex];
    }

    K93TextLayoutConfig *cfg = [K93TextLayoutConfig configFromSettings:self.settings viewportSize:vp];
    [[K93Theme themeForMode:self.settings.themeMode] applyToTextLayoutConfig:cfg];
    [self.paginator paginateWithConfig:cfg];

    NSInteger restored = [self.paginator globalPageIndexForGlobalCharOffset:self.anchorCharOffset];
    if (restored < 0) restored = 0;
    if (self.paginator.totalPageCount > 0 && restored >= self.paginator.totalPageCount) {
        restored = self.paginator.totalPageCount - 1;
    }
    self.currentPageIndex = restored;
    [self refreshCurrentPageDisplay];
}

- (void)refreshCurrentPageDisplay {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    self.currentPageIndex = MAX(0, MIN(self.currentPageIndex, self.paginator.totalPageCount - 1));
    self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:self.currentPageIndex];

    self.pageView.pageIndex = self.currentPageIndex;
    self.pageView.highlights = self.bookHighlights;
    [self.pageView setNeedsDisplay];

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    [self.chrome updatePageIndex:self.currentPageIndex
                      totalPages:self.paginator.totalPageCount
                    chapterTitle:slice.chapterTitle];
    [self updateBookmarkIndicator];
    [self persistProgress];
}

- (void)updateBookmarkIndicator {
    NSArray<K93Bookmark *> *bms = [[K93Database sharedDatabase] bookmarksForBookId:self.book.bookId];
    BOOL found = NO;
    for (K93Bookmark *bm in bms) {
        if (bm.pageIndex == self.currentPageIndex) {
            found = YES;
            break;
        }
    }
    self.chrome.currentPageBookmarked = found;
}

- (void)persistProgress {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    double progress = (double)(self.currentPageIndex + 1) / (double)self.paginator.totalPageCount;
    [[K93Database sharedDatabase] updateProgressForBookId:self.book.bookId
                                              currentPage:self.currentPageIndex
                                               totalPages:self.paginator.totalPageCount
                                           currentChapter:(slice ? slice.chapterIndex : 0)
                                               charOffset:self.anchorCharOffset
                                                 progress:progress];
}

- (void)goToPageIndex:(NSInteger)pageIndex {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(pageIndex, self.paginator.totalPageCount - 1));
    self.currentPageIndex = clamped;
    [self refreshCurrentPageDisplay];
}

#pragma mark - K93ReaderChromeDelegate

- (void)readerChromeDidRequestPreviousPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.currentPageIndex > 0) {
        [self goToPageIndex:self.currentPageIndex - 1];
    } else {
        [self.chrome showToastMessage:@"Beginning of book"];
    }
}

- (void)readerChromeDidRequestNextPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.paginator && self.currentPageIndex + 1 < self.paginator.totalPageCount) {
        [self goToPageIndex:self.currentPageIndex + 1];
    } else {
        [self.chrome showToastMessage:@"End of book"];
    }
}

- (void)readerChrome:(K93ReaderChrome *)chrome didScrubToPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    [self goToPageIndex:pageIndex];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didToggleHUD:(BOOL)visible {
    (void)chrome;
    (void)visible;
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)readerChromeDidTapBack:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self persistProgress];
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)readerChromeDidTapBookmark:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.paginator) return;
    K93Database *db = [K93Database sharedDatabase];
    NSArray<K93Bookmark *> *bms = [db bookmarksForBookId:self.book.bookId];
    for (K93Bookmark *bm in bms) {
        if (bm.pageIndex == self.currentPageIndex) {
            [db deleteBookmarkWithId:bm.bookmarkId];
            self.chrome.currentPageBookmarked = NO;
            [self.chrome showToastMessage:@"Bookmark removed"];
            return;
        }
    }

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    K93Bookmark *bm = [[K93Bookmark alloc] init];
    bm.bookId = self.book.bookId;
    bm.pageIndex = self.currentPageIndex;
    bm.chapterIndex = slice ? slice.chapterIndex : 0;
    bm.charOffset = self.anchorCharOffset;
    bm.label = slice.chapterTitle.length > 0
        ? [NSString stringWithFormat:@"%@ (p.%ld)", slice.chapterTitle, (long)(self.currentPageIndex + 1)]
        : [NSString stringWithFormat:@"Page %ld", (long)(self.currentPageIndex + 1)];
    bm.excerpt = [self.paginator excerptForPageIndex:self.currentPageIndex maxLength:90] ?: @"";
    [db addBookmark:bm];
    self.chrome.currentPageBookmarked = YES;
    [self.chrome showToastMessage:@"Bookmark added"];
}

- (void)readerChromeDidTapHighlight:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.paginator) return;
    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    if (!slice) return;
    NSString *excerpt = [self.paginator excerptForPageIndex:self.currentPageIndex maxLength:120] ?: @"";

    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Add Highlight & Note"
                                            message:excerpt
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Optional note...";
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        K93Highlight *hl = [[K93Highlight alloc] init];
        hl.bookId = s.book.bookId;
        hl.chapterIndex = slice.chapterIndex;
        hl.charOffset = (NSInteger)slice.attributedRange.location;
        hl.charLength = (NSInteger)MIN(slice.attributedRange.length, (NSUInteger)80);
        hl.pageIndex = s.currentPageIndex;
        hl.selectedText = excerpt;
        hl.note = alert.textFields[0].text ?: @"";
        hl.colorHex = @"#FFE58F";
        [[K93Database sharedDatabase] addHighlight:hl];
        s.bookHighlights = [[K93Database sharedDatabase] highlightsForBookId:s.book.bookId] ?: @[];
        [s refreshCurrentPageDisplay];
        [s.chrome showToastMessage:@"Highlight saved"];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)readerChromeDidTapTOC:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93Database *db = [K93Database sharedDatabase];
    K93TOCBookmarksViewController *tocVC =
        [[K93TOCBookmarksViewController alloc] initWithTOCItems:(self.document.tableOfContents ?: @[])
                                                      bookmarks:[db bookmarksForBookId:self.book.bookId]
                                                     highlights:[db highlightsForBookId:self.book.bookId]
                                                  searchEnabled:YES];
    __weak typeof(self) weakSelf = self;
    tocVC.onSelectTOCItem = ^(K93TOCItem *item) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator) return;
        NSInteger page = [s.paginator globalPageIndexForChapter:MAX(0, item.chapterIndex) charOffsetInChapter:0];
        [s goToPageIndex:page];
    };
    tocVC.onSelectBookmark = ^(K93Bookmark *bm) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator) return;
        NSInteger page = (bm.charOffset > 0)
            ? [s.paginator globalPageIndexForGlobalCharOffset:bm.charOffset]
            : bm.pageIndex;
        [s goToPageIndex:page];
    };
    tocVC.onDeleteBookmark = ^(K93Bookmark *bm) {
        [[K93Database sharedDatabase] deleteBookmarkWithId:bm.bookmarkId];
        [weakSelf updateBookmarkIndicator];
    };
    tocVC.onSelectHighlight = ^(K93Highlight *hl) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator) return;
        NSInteger page = [s.paginator globalPageIndexForChapter:hl.chapterIndex charOffsetInChapter:hl.charOffset];
        [s goToPageIndex:page];
    };
    tocVC.onDeleteHighlight = ^(K93Highlight *hl) {
        [[K93Database sharedDatabase] deleteHighlightWithId:hl.highlightId];
        weakSelf.bookHighlights = [[K93Database sharedDatabase] highlightsForBookId:weakSelf.book.bookId] ?: @[];
        [weakSelf refreshCurrentPageDisplay];
    };
    tocVC.searchHandler = ^NSArray<K93SearchResult *> *(NSString *query) {
        return [weakSelf.paginator searchText:query maxResults:60] ?: @[];
    };
    tocVC.onSelectSearchResult = ^(K93SearchResult *res) {
        [weakSelf goToPageIndex:res.pageIndex];
    };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:tocVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)readerChromeDidTapSettings:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:self.settings
                                                                    mode:K93SettingsPanelModeText];
    __weak typeof(self) weakSelf = self;
    panel.onSettingsChanged = ^(K93BookSettings *updated) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.settings = updated;
        s.chrome.footerVisible = updated.showFooter;
        [[K93Database sharedDatabase] saveSettings:updated];
        [s applyThemeColors];
        [s.view setNeedsLayout];
        [s reflowPreservingPosition];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:panel];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)readerChromeDidTapSync:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93KoSyncClient *sync = [K93KoSyncClient sharedClient];
    if (!sync.isConfigured) {
        [self.chrome showToastMessage:@"Configure Sync in Library"];
        return;
    }

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"KOReader Sync"
                                                                   message:sync.serverURL
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Push Progress" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator || s.paginator.totalPageCount <= 0) return;
        double pct = (double)(s.currentPageIndex + 1) / (double)s.paginator.totalPageCount;
        NSString *progStr = [NSString stringWithFormat:@"%ld", (long)s.anchorCharOffset];
        [sync pushProgressForFileAtPath:s.book.filePath
                         progressString:progStr
                             percentage:pct
                             completion:^(BOOL ok, NSError * _Nullable err) {
            [s.chrome showToastMessage:(ok ? @"Sync pushed" : (err.localizedDescription ?: @"Sync failed"))];
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Pull Progress" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.paginator || s.paginator.totalPageCount <= 0) return;
        [sync pullProgressForFileAtPath:s.book.filePath completion:^(K93KoSyncProgress * _Nullable remote, NSError * _Nullable err) {
            if (err || !remote) {
                [s.chrome showToastMessage:(err.localizedDescription ?: @"No remote progress")];
                return;
            }
            NSInteger target = (NSInteger)llround(remote.percentage * (double)(s.paginator.totalPageCount - 1));
            [s goToPageIndex:target];
            [s.chrome showToastMessage:[NSString stringWithFormat:@"Pulled %.0f%% (%@)",
                                        remote.percentage * 100.0, remote.deviceName]];
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.chrome.topBar;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetWidth(self.view.bounds) - 60.0, 44.0, 44.0, 20.0);
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
