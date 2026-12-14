#import "K93DjVuReaderViewController.h"
#import "K93DjVuDocument.h"
#import "K93TiledDjVuView.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93ReaderChrome.h"
#import "K93SettingsPanel.h"
#import "K93TOCBookmarksViewController.h"
#import "K93KoSyncClient.h"
#import "K93ModuleRegistry.h"
#import "K93DictionaryViewController.h"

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
@property (nonatomic, weak, nullable) K93SettingsPanel *activeSettingsPanel;
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, assign) NSInteger columnIndex; /* 0=left, 1=right when twoPageSpread (2-Column) enabled */
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, assign) CGRect currentCropRect;
@property (nonatomic, assign) NSInteger renderedPage;
@property (nonatomic, assign) CGRect renderedBaseCropRect;
@property (nonatomic, assign) CGRect renderedEffectiveCropRect;
@property (nonatomic, assign) CGSize renderedViewportSize;
@property (nonatomic, assign) CGSize renderedTargetFrameSize;
@property (nonatomic, assign) K93PDFCropMode renderedCropMode;
@property (nonatomic, assign) K93ThemeMode renderedThemeMode;
@property (nonatomic, assign) BOOL renderedTwoColumn;
@end

@implementation K93DjVuReaderViewController

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _book = [book copy];
        _currentPage = MAX(0, book.currentPage);
        _columnIndex = 0;
        _renderedPage = -1;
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
    self.scrollView.decelerationRate = UIScrollViewDecelerationRateFast;
    self.scrollView.showsHorizontalScrollIndicator = NO;
    self.scrollView.showsVerticalScrollIndicator = NO;
    [self.view addSubview:self.scrollView];

    self.pageContainerView = [[UIView alloc] initWithFrame:self.scrollView.bounds];
    self.pageContainerView.userInteractionEnabled = NO;
    [self.scrollView addSubview:self.pageContainerView];

    /* Exact 1:1 underlay fills pageContainerView so CATiledLayer tiles align pixel-for-pixel. */
    self.underlayImageView = [[UIImageView alloc] initWithFrame:self.pageContainerView.bounds];
    self.underlayImageView.contentMode = UIViewContentModeScaleToFill;
    self.underlayImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.underlayImageView.userInteractionEnabled = NO;
    [self.pageContainerView addSubview:self.underlayImageView];

    self.doubleTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    self.doubleTapRecognizer.numberOfTapsRequired = 2;
    self.doubleTapRecognizer.delegate = self;
    [self.scrollView addGestureRecognizer:self.doubleTapRecognizer];

    self.chrome = [[K93ReaderChrome alloc] init];
    self.chrome.delegate = self;
    self.chrome.footerVisible = self.settings.showFooter;
    self.chrome.showProgressBar = YES;
    self.chrome.showHighlightButton = NO;
    self.chrome.showSearchButton = NO;
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    self.chrome.showDictionaryButton = [reg isModuleEnabled:K93ModuleIdDictionary];
    self.chrome.showSyncButton = [reg isModuleEnabled:K93ModuleIdKoSync];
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
    if (self.djvuDoc && self.renderedPage == self.currentPage &&
        !self.settings.twoPageSpread && self.scrollView.zoomScale <= 1.05 &&
        self.lastViewportSize.width >= 10.0 && self.lastViewportSize.height >= 10.0) {
        [self.djvuDoc preheatNeighborsForPage:self.currentPage
                                 viewportSize:self.lastViewportSize
                                     cropMode:self.settings.pdfCropMode
                                        theme:self.settings.themeMode];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self persistProgress];
    [self.djvuDoc cancelPendingPreheat];
    [self.djvuDoc clearCache];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) {
        [self.tiledView invalidate];
    }
}

- (void)dealloc {
    [self.tiledView invalidate];
    [self.tiledView removeFromSuperview];
    self.tiledView = nil;
    [self.chrome detach];
    [self.djvuDoc cancelPendingPreheat];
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
    self.pageContainerView.backgroundColor = theme.backgroundColor;
    [self.chrome applyTheme:theme];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (CGRect)effectiveCropRectFromBaseCrop:(CGRect)baseCrop {
    if (!self.settings.twoPageSpread || CGRectIsEmpty(baseCrop)) {
        return baseCrop;
    }
    /* KOReader-style 2-Column split with slight 2% center overlap so no glyph gets clipped */
    CGFloat halfW = baseCrop.size.width * 0.52;
    if (self.columnIndex == 0) {
        return CGRectMake(baseCrop.origin.x, baseCrop.origin.y, halfW, baseCrop.size.height);
    }
    return CGRectMake(baseCrop.origin.x + baseCrop.size.width - halfW,
                      baseCrop.origin.y, halfW, baseCrop.size.height);
}

- (void)rebuildTiledViewWithFrame:(CGRect)frame {
    if (self.tiledView) {
        [self.tiledView invalidate];
        [self.tiledView removeFromSuperview];
        self.tiledView = nil;
    }
    K93TiledDjVuView *tv = [[K93TiledDjVuView alloc] initWithFrame:frame
                                                          document:self.djvuDoc
                                                         pageIndex:self.currentPage
                                                          cropRect:self.currentCropRect
                                                             theme:self.settings.themeMode];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.pageContainerView addSubview:tv];
    self.tiledView = tv;
}

- (void)renderCurrentPageResetZoom:(BOOL)resetZoom {
    if (!self.djvuDoc || self.djvuDoc.pageCount <= 0) return;

    CGSize viewport = self.scrollView.bounds.size;
    if (viewport.width < 10.0 || viewport.height < 10.0) return;

    BOOL twoColumn = self.settings.twoPageSpread;
    if (!twoColumn) {
        self.columnIndex = 0;
    }

    /* Promote previous page's already-rendered 1x underlay as neighbor when stepping ±1 page. */
    if (!twoColumn && !self.renderedTwoColumn &&
        self.renderedPage >= 0 && labs(self.currentPage - self.renderedPage) == 1 &&
        self.underlayImageView.image != nil && !CGRectIsEmpty(self.renderedBaseCropRect) &&
        CGSizeEqualToSize(self.renderedViewportSize, viewport) &&
        self.renderedCropMode == self.settings.pdfCropMode &&
        self.renderedThemeMode == self.settings.themeMode) {
        [self.djvuDoc seedPreheatUnderlay:self.underlayImageView.image
                                 cropRect:self.renderedBaseCropRect
                                  forPage:self.renderedPage
                             viewportSize:viewport
                                 cropMode:self.settings.pdfCropMode
                                    theme:self.settings.themeMode];
    }

    /* 1. Try instant zero-stall hit from background (page±1) pre-heat cache first. */
    CGRect baseCrop = CGRectZero;
    UIImage *underlay = nil;
    if (!twoColumn) {
        underlay = [self.djvuDoc preheatedUnderlayForPage:self.currentPage
                                             viewportSize:viewport
                                                 cropMode:self.settings.pdfCropMode
                                                    theme:self.settings.themeMode
                                              outCropRect:&baseCrop];
    }

    if (CGRectIsEmpty(baseCrop)) {
        baseCrop = [self.djvuDoc autoCropBoxForPage:self.currentPage mode:self.settings.pdfCropMode];
        if (CGRectIsEmpty(baseCrop)) {
            baseCrop = [self.djvuDoc mediaBoxForPage:self.currentPage];
        }
    }

    CGRect effectiveCrop = [self effectiveCropRectFromBaseCrop:baseCrop];
    self.currentCropRect = effectiveCrop;

    CGSize targetFrameSize = [K93DjVuDocument targetSizeForCropRect:effectiveCrop
                                                         inViewport:viewport
                                                           cropMode:self.settings.pdfCropMode];
    if (targetFrameSize.width < 1.0 || targetFrameSize.height < 1.0) {
        return;
    }

    if (underlay == nil) {
        underlay = [self.djvuDoc renderUnderlayForPage:self.currentPage
                                              cropRect:effectiveCrop
                                            targetSize:targetFrameSize
                                                 theme:self.settings.themeMode];
    }

    /* Fast in-place theme refresh when page & geometry haven't changed (keeps user's zoom!). */
    BOOL geometryUnchanged = (!resetZoom &&
                              self.tiledView != nil &&
                              self.renderedPage == self.currentPage &&
                              CGRectEqualToRect(self.renderedEffectiveCropRect, effectiveCrop) &&
                              fabs(self.renderedTargetFrameSize.width - targetFrameSize.width) < 0.5 &&
                              fabs(self.renderedTargetFrameSize.height - targetFrameSize.height) < 0.5);

    if (geometryUnchanged) {
        self.underlayImageView.image = underlay;
        [self.tiledView configureWithDocument:self.djvuDoc
                                    pageIndex:self.currentPage
                                     cropRect:effectiveCrop
                                        theme:self.settings.themeMode];
    } else {
        if (self.tiledView) {
            [self.tiledView invalidate];
            [self.tiledView removeFromSuperview];
            self.tiledView = nil;
        }

        if (self.scrollView.zoomScale != 1.0) {
            self.scrollView.zoomScale = 1.0;
        }

        CGRect localBounds = CGRectMake(0.0, 0.0, targetFrameSize.width, targetFrameSize.height);
        self.pageContainerView.frame = localBounds;
        self.underlayImageView.frame = localBounds;
        self.underlayImageView.image = underlay;

        [self rebuildTiledViewWithFrame:localBounds];

        self.scrollView.contentSize = targetFrameSize;
        [self centerPageContainerView];
        self.scrollView.contentOffset = CGPointZero;
    }

    self.renderedPage = self.currentPage;
    self.renderedBaseCropRect = baseCrop;
    self.renderedEffectiveCropRect = effectiveCrop;
    self.renderedViewportSize = viewport;
    self.renderedTargetFrameSize = targetFrameSize;
    self.renderedCropMode = self.settings.pdfCropMode;
    self.renderedThemeMode = self.settings.themeMode;
    self.renderedTwoColumn = twoColumn;

    NSString *chapterTitle = [self outlineTitleForPage:self.currentPage];
    if (twoColumn) {
        NSString *colTag = (self.columnIndex == 0) ? @"Col 1/2" : @"Col 2/2";
        chapterTitle = (chapterTitle.length > 0)
            ? [NSString stringWithFormat:@"%@ - %@", chapterTitle, colTag]
            : colTag;
    }
    [self.chrome updatePageIndex:self.currentPage
                      totalPages:self.djvuDoc.pageCount
                    chapterTitle:chapterTitle];
    [self updateBookmarkIndicator];
    [self persistProgress];

    /* 3. Background pre-heat (page+1) and (page-1) on low-priority serial queue (strict 2-page LRU). */
    if (!twoColumn && self.scrollView.zoomScale <= 1.05) {
        [self.djvuDoc preheatNeighborsForPage:self.currentPage
                                 viewportSize:viewport
                                     cropMode:self.settings.pdfCropMode
                                        theme:self.settings.themeMode];
    } else {
        [self.djvuDoc cancelPendingPreheat];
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
    if (clamped == self.currentPage && self.columnIndex == 0 &&
        self.underlayImageView.image != nil && self.tiledView != nil) {
        return;
    }
    [self.djvuDoc cancelPendingPreheat];
    self.currentPage = clamped;
    self.columnIndex = 0;
    [self renderCurrentPageResetZoom:YES];
}

- (BOOL)isSettingsCardPresented {
    K93SettingsPanel *panel = self.activeSettingsPanel;
    return (panel != nil && panel.parentViewController != nil);
}

#pragma mark - Zooming (CATiledLayer 1.0x -> 8.0x)

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == self.doubleTapRecognizer) {
        if ([self isSettingsCardPresented]) {
            return NO;
        }
        UIView *v = touch.view;
        if ([v isKindOfClass:[UIControl class]]) return NO;
        if (self.chrome.isHUDVisible) {
            if ([v isDescendantOfView:self.chrome.topBar] ||
                [v isDescendantOfView:self.chrome.bottomScrubBar]) {
                return NO;
            }
            CGPoint pt = [touch locationInView:self.view];
            if (CGRectContainsPoint(self.chrome.topBar.frame, pt) ||
                CGRectContainsPoint(self.chrome.bottomScrubBar.frame, pt)) {
                return NO;
            }
        }
    }
    return YES;
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)gr {
    if ([self isSettingsCardPresented]) return;
    [self.djvuDoc cancelPendingPreheat];

    if (self.scrollView.zoomScale > 1.05) {
        [self.scrollView setZoomScale:1.0 animated:YES];
    } else {
        CGPoint pt = [gr locationInView:self.pageContainerView];
        CGFloat zoomScale = 2.5;
        CGSize viewSize = self.scrollView.bounds.size;
        CGSize targetSize = CGSizeMake(viewSize.width / zoomScale,
                                       viewSize.height / zoomScale);
        CGSize pageSize = self.pageContainerView.bounds.size;
        CGFloat clampedX = MAX(0.0, MIN(pt.x, pageSize.width));
        CGFloat clampedY = MAX(0.0, MIN(pt.y, pageSize.height));
        CGFloat originX = clampedX - targetSize.width * 0.5;
        CGFloat originY = clampedY - targetSize.height * 0.5;
        if (pageSize.width > targetSize.width) {
            originX = MAX(0.0, MIN(originX, pageSize.width - targetSize.width));
        } else {
            originX = (pageSize.width - targetSize.width) * 0.5;
        }
        if (pageSize.height > targetSize.height) {
            originY = MAX(0.0, MIN(originY, pageSize.height - targetSize.height));
        } else {
            originY = (pageSize.height - targetSize.height) * 0.5;
        }
        CGRect rect = CGRectMake(originX, originY, targetSize.width, targetSize.height);
        [self.scrollView zoomToRect:rect animated:YES];
    }
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    (void)scrollView;
    return self.pageContainerView;
}

- (void)scrollViewWillBeginZooming:(UIScrollView *)scrollView withView:(UIView *)view {
    (void)scrollView;
    (void)view;
    [self.djvuDoc cancelPendingPreheat];
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    (void)scrollView;
    [self centerPageContainerView];
}

- (void)scrollViewDidEndZooming:(UIScrollView *)scrollView withView:(UIView *)view atScale:(CGFloat)scale {
    (void)scrollView;
    (void)view;
    [self centerPageContainerView];
    if (scale <= 1.05 && !self.settings.twoPageSpread &&
        self.lastViewportSize.width >= 10.0 && self.lastViewportSize.height >= 10.0) {
        [self.djvuDoc preheatNeighborsForPage:self.currentPage
                                 viewportSize:self.lastViewportSize
                                     cropMode:self.settings.pdfCropMode
                                        theme:self.settings.themeMode];
    }
}

#pragma mark - K93ReaderChromeDelegate

- (BOOL)readerChromeShouldHandleGestures:(K93ReaderChrome *)chrome {
    (void)chrome;
    return (![self isSettingsCardPresented] && self.scrollView.zoomScale <= 1.05);
}

- (void)readerChromeDidRequestPreviousPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.settings.twoPageSpread && self.columnIndex > 0) {
        self.columnIndex = 0;
        [self renderCurrentPageResetZoom:YES];
        return;
    }
    if (self.currentPage > 0) {
        [self.djvuDoc cancelPendingPreheat];
        self.currentPage -= 1;
        self.columnIndex = self.settings.twoPageSpread ? 1 : 0;
        [self renderCurrentPageResetZoom:YES];
    } else {
        [self.chrome showToastMessage:@"First page"];
    }
}

- (void)readerChromeDidRequestNextPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.settings.twoPageSpread && self.columnIndex == 0) {
        self.columnIndex = 1;
        [self renderCurrentPageResetZoom:YES];
        return;
    }
    if (self.djvuDoc && self.currentPage + 1 < self.djvuDoc.pageCount) {
        [self.djvuDoc cancelPendingPreheat];
        self.currentPage += 1;
        self.columnIndex = 0;
        [self renderCurrentPageResetZoom:YES];
    } else {
        [self.chrome showToastMessage:@"Last page"];
    }
}

- (void)readerChrome:(K93ReaderChrome *)chrome didScrubToPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    [self goToPage:pageIndex];
}

- (nullable NSString *)readerChrome:(K93ReaderChrome *)chrome previewSubtitleForPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    NSString *title = [self outlineTitleForPage:pageIndex];
    return title.length > 0 ? title : nil;
}

- (void)readerChromeDidRequestGoToPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.djvuDoc || self.djvuDoc.pageCount <= 0) return;
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [K93ReaderChrome goToPageAlertWithCurrentPage:self.currentPage
                                                                  totalPages:self.djvuDoc.pageCount
                                                                   onConfirm:^(NSInteger pageIndex) {
        [weakSelf goToPage:pageIndex];
    }];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didSelectThemeMode:(K93ThemeMode)themeMode {
    (void)chrome;
    if (self.settings.themeMode == themeMode) return;
    self.settings.themeMode = themeMode;
    [[K93Database sharedDatabase] saveSettings:self.settings];
    [K93Theme setSavedGlobalThemeMode:themeMode];
    [self.djvuDoc cancelPendingPreheat];
    [self applyTheme];
    [self renderCurrentPageResetZoom:NO];
}

- (void)readerChromeDidTapSearch:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self.chrome showToastMessage:@"Text search is for reflowable books"];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didToggleHUD:(BOOL)visible {
    (void)chrome;
    (void)visible;
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)readerChromeDidTapBack:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self persistProgress];
    [self.djvuDoc cancelPendingPreheat];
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
    tocVC.theme = [K93Theme themeForMode:self.settings.themeMode];
    tocVC.currentPageIndex = self.currentPage;
    tocVC.initialSegmentIndex = 0;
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
    if ([self isSettingsCardPresented]) {
        [self.activeSettingsPanel dismissFloatingCardAnimated:YES];
        self.activeSettingsPanel = nil;
        return;
    }
    K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:self.settings
                                                                    mode:K93SettingsPanelModePDF];
    panel.showProgressBar = self.chrome.showProgressBar;
    __weak typeof(self) weakSelf = self;
    panel.onProgressBarChanged = ^(BOOL showProgressBar) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.chrome.showProgressBar = showProgressBar;
    };
    panel.onSettingsChanged = ^(K93BookSettings *updated) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        BOOL cropOrLayoutChanged = (strongSelf.settings.pdfCropMode != updated.pdfCropMode ||
                                    strongSelf.settings.twoPageSpread != updated.twoPageSpread ||
                                    strongSelf.settings.showFooter != updated.showFooter);
        BOOL themeChanged = (strongSelf.settings.themeMode != updated.themeMode);
        strongSelf.settings = updated;
        strongSelf.chrome.footerVisible = updated.showFooter;
        [[K93Database sharedDatabase] saveSettings:updated];
        if (themeChanged) {
            [K93Theme setSavedGlobalThemeMode:updated.themeMode];
        }
        if (cropOrLayoutChanged || themeChanged) {
            [strongSelf.djvuDoc cancelPendingPreheat];
        }
        [strongSelf applyTheme];
        [strongSelf.view setNeedsLayout];
        [strongSelf renderCurrentPageResetZoom:cropOrLayoutChanged];
    };
    self.activeSettingsPanel = panel;
    [panel presentAsFloatingCardFromViewController:self
                                        anchorRect:[self.chrome settingsButtonRectInHostView]];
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
    if (self.chrome.syncButton) {
        sheet.popoverPresentationController.sourceView = self.chrome.syncButton;
        sheet.popoverPresentationController.sourceRect = self.chrome.syncButton.bounds;
    } else {
        sheet.popoverPresentationController.sourceView = self.chrome.topBar;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetWidth(self.view.bounds) - 60.0, 44.0, 44.0, 20.0);
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)readerChromeDidTapDictionary:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdDictionary]) return;
    [K93DictionaryViewController presentFromViewController:self
                                               initialWord:nil
                                                 themeMode:self.settings.themeMode];
}

@end
