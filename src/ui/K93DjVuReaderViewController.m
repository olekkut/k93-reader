#import "K93DjVuReaderViewController.h"
#import "K93DjVuDocument.h"
#import "K93TiledDjVuView.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93ReaderChrome.h"
#import "K93SettingsPanel.h"
#import "K93TOCBookmarksViewController.h"
#import "K93KoSyncClient.h"

@interface K93DjVuReaderViewController () <UIScrollViewDelegate, UIGestureRecognizerDelegate, K93ReaderChromeDelegate>
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, strong, nullable) K93DjVuDocument *djvuDoc;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *pageContainerView;
@property (nonatomic, strong) UIImageView *underlayImageView;
@property (nonatomic, strong, nullable) K93TiledDjVuView *tiledView;
@property (nonatomic, strong) UITapGestureRecognizer *doubleTapRecognizer;
@property (nonatomic, strong) K93ReaderChrome *chrome;
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, assign) CGRect currentCropRect;
@end

@implementation K93DjVuReaderViewController

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _book = [book copy];
        _currentPage = MAX(0, book.currentPage);
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.settings = [[K93Database sharedDatabase] settingsForBookId:self.book.bookId];
    if (!self.settings) {
        self.settings = [K93BookSettings defaultSettingsForBookId:self.book.bookId];
    }

    self.djvuDoc = [[K93DjVuDocument alloc] initWithFilePath:self.book.filePath];
    if (self.djvuDoc && self.djvuDoc.pageCount > 0) {
        if (self.currentPage >= self.djvuDoc.pageCount) {
            self.currentPage = self.djvuDoc.pageCount - 1;
        }
    } else {
        self.currentPage = 0;
    }

    self.scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.scrollView.delegate = self;
    self.scrollView.minimumZoomScale = 1.0;
    self.scrollView.maximumZoomScale = 8.0;
    self.scrollView.bouncesZoom = YES;
    self.scrollView.showsHorizontalScrollIndicator = NO;
    self.scrollView.showsVerticalScrollIndicator = NO;
    [self.view addSubview:self.scrollView];

    self.pageContainerView = [[UIView alloc] initWithFrame:self.scrollView.bounds];
    self.pageContainerView.backgroundColor = [UIColor clearColor];
    [self.scrollView addSubview:self.pageContainerView];

    self.underlayImageView = [[UIImageView alloc] initWithFrame:self.pageContainerView.bounds];
    self.underlayImageView.contentMode = UIViewContentModeScaleAspectFit;
    self.underlayImageView.userInteractionEnabled = NO;
    [self.pageContainerView addSubview:self.underlayImageView];

    self.doubleTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    self.doubleTapRecognizer.numberOfTapsRequired = 2;
    self.doubleTapRecognizer.delegate = self;
    [self.scrollView addGestureRecognizer:self.doubleTapRecognizer];

    self.chrome = [[K93ReaderChrome alloc] init];
    self.chrome.delegate = self;
    self.chrome.footerVisible = self.settings.showFooter;
    self.chrome.showHighlightButton = NO;
    [self.chrome attachToView:self.view];
    [self.chrome setBookTitle:(self.book.title.length > 0 ? self.book.title : self.book.fileName)];

    if (self.chrome.tapRecognizer) {
        [self.chrome.tapRecognizer requireGestureRecognizerToFail:self.doubleTapRecognizer];
    }

    [self applyTheme];

    if (!self.djvuDoc || self.djvuDoc.pageCount <= 0) {
        [self.chrome showToastMessage:@"Unable to open DjVu file"];
    }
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
    [self.tiledView cancelAndClear];
    [self.tiledView removeFromSuperview];
    self.tiledView = nil;
    [self.chrome detach];
    [self.djvuDoc clearCache];
}

- (BOOL)prefersStatusBarHidden {
    return !self.chrome.isHUDVisible;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return [K93Theme themeForMode:self.settings.themeMode].statusBarStyle;
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [self.djvuDoc clearCache];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat footerH = self.settings.showFooter ? 24.0 : 0.0;
    CGRect contentFrame = CGRectMake(0.0, 0.0, CGRectGetWidth(bounds), MAX(100.0, CGRectGetHeight(bounds) - footerH));
    self.scrollView.frame = contentFrame;
    [self.chrome layoutInBounds:bounds];

    if (!CGSizeEqualToSize(self.lastViewportSize, contentFrame.size)) {
        self.lastViewportSize = contentFrame.size;
        [self renderCurrentPageResetZoom:YES];
    }
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.backgroundColor;
    self.scrollView.backgroundColor = theme.backgroundColor;
    [self.chrome applyTheme:theme];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)rebuildTiledViewWithFrame:(CGRect)frame {
    if (self.tiledView) {
        [self.tiledView cancelAndClear];
        [self.tiledView removeFromSuperview];
        self.tiledView = nil;
    }
    K93TiledDjVuView *tv = [[K93TiledDjVuView alloc] initWithFrame:frame];
    [tv configureWithDocument:self.djvuDoc
                    pageIndex:self.currentPage
                     cropRect:self.currentCropRect
                        theme:self.settings.themeMode];
    [self.pageContainerView addSubview:tv];
    self.tiledView = tv;
}

- (void)renderCurrentPageResetZoom:(BOOL)resetZoom {
    if (!self.djvuDoc || self.djvuDoc.pageCount <= 0) return;

    CGSize viewport = self.scrollView.bounds.size;
    if (viewport.width < 10.0 || viewport.height < 10.0) return;

    if (resetZoom) {
        self.scrollView.zoomScale = 1.0;
    }

    CGFloat screenScale = [UIScreen mainScreen].scale;
    CGRect cropBox = [self.djvuDoc autoCropBoxForPage:self.currentPage mode:self.settings.pdfCropMode];
    if (CGRectIsEmpty(cropBox)) {
        cropBox = [self.djvuDoc mediaBoxForPage:self.currentPage];
    }
    self.currentCropRect = cropBox;

    CGFloat aspect = (cropBox.size.height > 0.0) ? (cropBox.size.width / cropBox.size.height) : 0.75;
    CGSize targetFrameSize;
    if (self.settings.pdfCropMode == K93PDFCropModeFitWidth) {
        CGFloat fitH = viewport.width / MAX(0.1, aspect);
        targetFrameSize = CGSizeMake(viewport.width, MAX(viewport.height, fitH));
    } else {
        if (viewport.width / viewport.height > aspect) {
            targetFrameSize = CGSizeMake(viewport.height * aspect, viewport.height);
        } else {
            targetFrameSize = CGSizeMake(viewport.width, viewport.width / MAX(0.1, aspect));
        }
    }

    /* Fast 1x underlay so page turns have zero white flash while CATiledLayer paints */
    UIImage *underlay = [self.djvuDoc renderPage:self.currentPage
                                        cropRect:cropBox
                                      targetSize:targetFrameSize
                                           scale:screenScale
                                           theme:self.settings.themeMode];

    CGRect localBounds = CGRectMake(0.0, 0.0, targetFrameSize.width, targetFrameSize.height);
    self.pageContainerView.frame = localBounds;
    self.underlayImageView.frame = localBounds;
    self.underlayImageView.image = underlay;

    [self rebuildTiledViewWithFrame:localBounds];

    self.scrollView.contentSize = targetFrameSize;
    [self centerPageContainerView];
    if (resetZoom) {
        self.scrollView.contentOffset = CGPointZero;
    }

    NSString *chapterTitle = [self outlineTitleForPage:self.currentPage];
    [self.chrome updatePageIndex:self.currentPage
                      totalPages:self.djvuDoc.pageCount
                    chapterTitle:chapterTitle];
    [self updateBookmarkIndicator];
    [self persistProgress];

    /* Background pre-render next page underlay for instant page turns */
    if (self.currentPage + 1 < self.djvuDoc.pageCount) {
        [self.djvuDoc prerenderPageAsync:self.currentPage + 1
                              targetSize:targetFrameSize
                                   scale:screenScale
                                cropMode:self.settings.pdfCropMode
                                   theme:self.settings.themeMode];
    }
}

- (void)centerPageContainerView {
    CGSize boundsSize = self.scrollView.bounds.size;
    CGRect frameToCenter = self.pageContainerView.frame;
    frameToCenter.origin.x = (frameToCenter.size.width < boundsSize.width)
        ? (boundsSize.width - frameToCenter.size.width) * 0.5 : 0.0;
    frameToCenter.origin.y = (frameToCenter.size.height < boundsSize.height)
        ? (boundsSize.height - frameToCenter.size.height) * 0.5 : 0.0;
    self.pageContainerView.frame = frameToCenter;
}

- (NSString *)outlineTitleForPage:(NSInteger)pageIndex {
    NSString *best = @"";
    for (K93TOCItem *item in self.djvuDoc.tableOfContents) {
        if (item.pageIndex >= 0 && item.pageIndex <= pageIndex) {
            best = item.title ?: @"";
        }
    }
    return best;
}

- (void)updateBookmarkIndicator {
    NSArray<K93Bookmark *> *bms = [[K93Database sharedDatabase] bookmarksForBookId:self.book.bookId];
    BOOL found = NO;
    for (K93Bookmark *bm in bms) {
        if (bm.pageIndex == self.currentPage) {
            found = YES;
            break;
        }
    }
    self.chrome.currentPageBookmarked = found;
}

- (void)persistProgress {
    if (!self.djvuDoc || self.djvuDoc.pageCount <= 0) return;
    double progress = (double)(self.currentPage + 1) / (double)self.djvuDoc.pageCount;
    [[K93Database sharedDatabase] updateProgressForBookId:self.book.bookId
                                              currentPage:self.currentPage
                                               totalPages:self.djvuDoc.pageCount
                                           currentChapter:0
                                               charOffset:0
                                                 progress:progress];
}

- (void)goToPage:(NSInteger)pageIndex {
    if (!self.djvuDoc || self.djvuDoc.pageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(pageIndex, self.djvuDoc.pageCount - 1));
    if (clamped == self.currentPage && self.underlayImageView.image != nil) return;
    self.currentPage = clamped;
    [self renderCurrentPageResetZoom:YES];
}

#pragma mark - Zooming (CATiledLayer 1.0x -> 8.0x)

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == self.doubleTapRecognizer) {
        UIView *v = touch.view;
        if ([v isKindOfClass:[UIControl class]]) return NO;
        if (self.chrome.isHUDVisible) {
            if ([v isDescendantOfView:self.chrome.topBar] ||
                [v isDescendantOfView:self.chrome.bottomScrubBar]) {
                return NO;
            }
        }
    }
    return YES;
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)gr {
    if (self.scrollView.zoomScale > 1.05) {
        [self.scrollView setZoomScale:1.0 animated:YES];
    } else {
        CGPoint pt = [gr locationInView:self.pageContainerView];
        CGFloat zoomScale = 2.5;
        CGSize size = CGSizeMake(self.scrollView.bounds.size.width / zoomScale,
                                 self.scrollView.bounds.size.height / zoomScale);
        CGFloat x = pt.x - size.width * 0.5;
        CGFloat y = pt.y - size.height * 0.5;
        CGFloat maxX = MAX(0.0, self.pageContainerView.bounds.size.width - size.width);
        CGFloat maxY = MAX(0.0, self.pageContainerView.bounds.size.height - size.height);
        x = MAX(0.0, MIN(x, maxX));
        y = MAX(0.0, MIN(y, maxY));
        CGRect rect = CGRectMake(x, y, size.width, size.height);
        [self.scrollView zoomToRect:rect animated:YES];
    }
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    (void)scrollView;
    return self.pageContainerView;
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    (void)scrollView;
    [self centerPageContainerView];
}

#pragma mark - K93ReaderChromeDelegate

- (BOOL)readerChromeShouldHandleGestures:(K93ReaderChrome *)chrome {
    (void)chrome;
    return (self.scrollView.zoomScale <= 1.05);
}

- (void)readerChromeDidRequestPreviousPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.currentPage > 0) {
        [self goToPage:self.currentPage - 1];
    } else {
        [self.chrome showToastMessage:@"First page"];
    }
}

- (void)readerChromeDidRequestNextPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.djvuDoc && self.currentPage + 1 < self.djvuDoc.pageCount) {
        [self goToPage:self.currentPage + 1];
    } else {
        [self.chrome showToastMessage:@"Last page"];
    }
}

- (void)readerChrome:(K93ReaderChrome *)chrome didScrubToPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    [self goToPage:pageIndex];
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
    K93Database *db = [K93Database sharedDatabase];
    NSArray<K93Bookmark *> *bms = [db bookmarksForBookId:self.book.bookId];
    for (K93Bookmark *bm in bms) {
        if (bm.pageIndex == self.currentPage) {
            [db deleteBookmarkWithId:bm.bookmarkId];
            self.chrome.currentPageBookmarked = NO;
            [self.chrome showToastMessage:@"Bookmark removed"];
            return;
        }
    }
    K93Bookmark *bm = [[K93Bookmark alloc] init];
    bm.bookId = self.book.bookId;
    bm.pageIndex = self.currentPage;
    bm.label = [NSString stringWithFormat:@"Page %ld", (long)(self.currentPage + 1)];
    bm.excerpt = [self outlineTitleForPage:self.currentPage];
    [db addBookmark:bm];
    self.chrome.currentPageBookmarked = YES;
    [self.chrome showToastMessage:@"Bookmark added"];
}

- (void)readerChromeDidTapTOC:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93Database *db = [K93Database sharedDatabase];
    K93TOCBookmarksViewController *tocVC =
        [[K93TOCBookmarksViewController alloc] initWithTOCItems:(self.djvuDoc.tableOfContents ?: @[])
                                                      bookmarks:[db bookmarksForBookId:self.book.bookId]
                                                     highlights:[db highlightsForBookId:self.book.bookId]
                                                  searchEnabled:NO];
    __weak typeof(self) weakSelf = self;
    tocVC.onSelectTOCItem = ^(K93TOCItem *item) {
        if (item.pageIndex >= 0) [weakSelf goToPage:item.pageIndex];
    };
    tocVC.onSelectBookmark = ^(K93Bookmark *bm) {
        [weakSelf goToPage:bm.pageIndex];
    };
    tocVC.onDeleteBookmark = ^(K93Bookmark *bm) {
        [[K93Database sharedDatabase] deleteBookmarkWithId:bm.bookmarkId];
        [weakSelf updateBookmarkIndicator];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:tocVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)readerChromeDidTapSettings:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:self.settings
                                                                    mode:K93SettingsPanelModePDF];
    __weak typeof(self) weakSelf = self;
    panel.onSettingsChanged = ^(K93BookSettings *updated) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.settings = updated;
        strongSelf.chrome.footerVisible = updated.showFooter;
        [[K93Database sharedDatabase] saveSettings:updated];
        [strongSelf applyTheme];
        [strongSelf.view setNeedsLayout];
        [strongSelf renderCurrentPageResetZoom:YES];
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
        if (!s || !s.djvuDoc || s.djvuDoc.pageCount <= 0) return;
        double pct = (double)(s.currentPage + 1) / (double)s.djvuDoc.pageCount;
        NSString *progStr = [NSString stringWithFormat:@"%ld", (long)(s.currentPage + 1)];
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
        if (!s || !s.djvuDoc || s.djvuDoc.pageCount <= 0) return;
        [sync pullProgressForFileAtPath:s.book.filePath completion:^(K93KoSyncProgress * _Nullable remote, NSError * _Nullable err) {
            if (err || !remote) {
                [s.chrome showToastMessage:(err.localizedDescription ?: @"No remote progress")];
                return;
            }
            NSInteger target = (NSInteger)llround(remote.percentage * (double)(s.djvuDoc.pageCount - 1));
            [s goToPage:target];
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
