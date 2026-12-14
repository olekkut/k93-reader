#import "K93CBZReaderViewController.h"
#import "K93CBZDocument.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93ReaderChrome.h"
#import "K93SettingsPanel.h"
#import "K93TOCBookmarksViewController.h"
#import "K93KoSyncClient.h"
#import "K93ModuleRegistry.h"

static NSString * const kK93CBZShowProgressBarKey = @"K93PrefShowProgressBar";

@interface K93CBZReaderViewController () <UIScrollViewDelegate, UIGestureRecognizerDelegate, K93ReaderChromeDelegate>
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, strong, nullable) K93CBZDocument *cbzDoc;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *spreadContainer;
@property (nonatomic, strong) UIImageView *leftImageView;
@property (nonatomic, strong) UIImageView *rightImageView;
@property (nonatomic, strong) UITapGestureRecognizer *doubleTapRecognizer;
@property (nonatomic, strong) K93ReaderChrome *chrome;
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, strong) dispatch_queue_t zoomDecodeQueue;
@property (nonatomic, assign) NSUInteger fullResGeneration;
@property (nonatomic, assign) BOOL isShowingFullRes;
@property (nonatomic, assign) CGFloat loadedFullResScale;
@end

@implementation K93CBZReaderViewController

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

    self.cbzDoc = [[K93CBZDocument alloc] initWithFilePath:self.book.filePath];
    if (self.cbzDoc && self.cbzDoc.pageCount > 0) {
        if (self.currentPage >= self.cbzDoc.pageCount) {
            self.currentPage = self.cbzDoc.pageCount - 1;
        }
    } else {
        self.currentPage = 0;
    }

    self.zoomDecodeQueue = dispatch_queue_create("org.olekkut.k93reader.cbz.zoom", DISPATCH_QUEUE_SERIAL);
    self.loadedFullResScale = 1.0;

    self.scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.scrollView.delegate = self;
    self.scrollView.minimumZoomScale = 1.0;
    self.scrollView.maximumZoomScale = 4.0;
    self.scrollView.bouncesZoom = YES;
    self.scrollView.showsHorizontalScrollIndicator = NO;
    self.scrollView.showsVerticalScrollIndicator = NO;
    [self.view addSubview:self.scrollView];

    self.spreadContainer = [[UIView alloc] initWithFrame:self.scrollView.bounds];
    [self.scrollView addSubview:self.spreadContainer];

    self.leftImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.leftImageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.spreadContainer addSubview:self.leftImageView];

    self.rightImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.rightImageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.spreadContainer addSubview:self.rightImageView];

    self.doubleTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    self.doubleTapRecognizer.numberOfTapsRequired = 2;
    self.doubleTapRecognizer.delegate = self;
    [self.scrollView addGestureRecognizer:self.doubleTapRecognizer];

    self.chrome = [[K93ReaderChrome alloc] init];
    self.chrome.delegate = self;
    self.chrome.footerVisible = self.settings.showFooter;
    NSNumber *pbPref = [[NSUserDefaults standardUserDefaults] objectForKey:kK93CBZShowProgressBarKey];
    self.chrome.showProgressBar = pbPref ? [pbPref boolValue] : YES;
    self.chrome.rightToLeft = (self.settings.readingDirection == K93ReadingDirectionRTL);
    self.chrome.showHighlightButton = NO;
    self.chrome.showSearchButton = NO;
    self.chrome.showDictionaryButton = NO;
    self.chrome.showSyncButton = [[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdKoSync];
    [self.chrome attachToView:self.view];
    [self.chrome setBookTitle:(self.book.title.length > 0 ? self.book.title : self.book.fileName)];

    if (self.chrome.tapRecognizer) {
        [self.chrome.tapRecognizer requireGestureRecognizerToFail:self.doubleTapRecognizer];
    }

    [self applyTheme];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self persistProgress];
    if (self.isMovingFromParentViewController) {
        self.fullResGeneration++;
    }
}

- (void)dealloc {
    self.fullResGeneration++;
    [self.chrome detach];
    [self.cbzDoc clearCache];
}

- (BOOL)prefersStatusBarHidden {
    return !self.chrome.isHUDVisible;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return [K93Theme themeForMode:self.settings.themeMode].statusBarStyle;
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    self.fullResGeneration++;
    [self.cbzDoc clearCache];
    if (self.isShowingFullRes && self.scrollView.zoomScale <= 1.05) {
        [self restoreBaseResolutionImages];
    }
}

- (BOOL)isSpreadActiveForSize:(CGSize)size {
    return (self.settings.twoPageSpread && size.width > size.height && self.cbzDoc.pageCount > 1);
}

- (NSInteger)pageStepForCurrentLayout {
    return [self isSpreadActiveForSize:self.scrollView.bounds.size] ? 2 : 1;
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
        [self renderCurrentPagesResetZoom:YES];
    }
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.backgroundColor;
    self.scrollView.backgroundColor = theme.backgroundColor;
    self.spreadContainer.backgroundColor = theme.backgroundColor;
    [self.chrome applyTheme:theme];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)renderCurrentPagesResetZoom:(BOOL)resetZoom {
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return;

    CGSize vp = self.scrollView.bounds.size;
    if (vp.width < 10.0 || vp.height < 10.0) return;

    /* Cancel any pending full-res decode and release previous full-res bitmaps immediately. */
    self.fullResGeneration++;
    self.isShowingFullRes = NO;
    self.loadedFullResScale = 1.0;

    if (resetZoom || self.scrollView.zoomScale != 1.0) {
        self.scrollView.zoomScale = 1.0;
    }

    self.leftImageView.image = nil;
    self.rightImageView.image = nil;

    self.spreadContainer.frame = CGRectMake(0.0, 0.0, vp.width, vp.height);
    self.scrollView.contentSize = vp;
    self.scrollView.contentOffset = CGPointZero;

    BOOL spread = [self isSpreadActiveForSize:vp];
    BOOL rtl = (self.settings.readingDirection == K93ReadingDirectionRTL);
    BOOL autoCrop = (self.settings.pdfCropMode == K93PDFCropModeAutoCrop);
    CGFloat scale = [UIScreen mainScreen].scale;
    if (scale < 1.0) scale = 1.0;

    self.chrome.rightToLeft = rtl;

    if (spread && self.currentPage + 1 < self.cbzDoc.pageCount) {
        CGFloat halfW = floor(vp.width * 0.5);
        self.leftImageView.frame = CGRectMake(0.0, 0.0, halfW, vp.height);
        self.rightImageView.frame = CGRectMake(halfW, 0.0, vp.width - halfW, vp.height);
        self.rightImageView.hidden = NO;

        CGSize slotPixels = CGSizeMake(halfW * scale, vp.height * scale);
        UIImage *firstImg = [self.cbzDoc imageForPage:self.currentPage targetPixelSize:slotPixels autoCrop:autoCrop];
        UIImage *secondImg = [self.cbzDoc imageForPage:self.currentPage + 1 targetPixelSize:slotPixels autoCrop:autoCrop];

        if (rtl) {
            self.rightImageView.image = firstImg;
            self.leftImageView.image = secondImg;
        } else {
            self.leftImageView.image = firstImg;
            self.rightImageView.image = secondImg;
        }

        if (self.currentPage + 2 < self.cbzDoc.pageCount) {
            [self.cbzDoc predecodePageAsync:self.currentPage + 2 targetPixelSize:slotPixels autoCrop:autoCrop];
        }
    } else {
        self.leftImageView.frame = CGRectMake(0.0, 0.0, vp.width, vp.height);
        self.rightImageView.hidden = YES;
        self.rightImageView.image = nil;

        CGSize fullPixels = CGSizeMake(vp.width * scale, vp.height * scale);
        self.leftImageView.image = [self.cbzDoc imageForPage:self.currentPage targetPixelSize:fullPixels autoCrop:autoCrop];

        if (self.currentPage + 1 < self.cbzDoc.pageCount) {
            [self.cbzDoc predecodePageAsync:self.currentPage + 1 targetPixelSize:fullPixels autoCrop:autoCrop];
        }
    }

    NSString *entryName = (self.currentPage < (NSInteger)self.cbzDoc.entryNames.count)
        ? self.cbzDoc.entryNames[(NSUInteger)self.currentPage].lastPathComponent
        : @"";
    NSString *dirBadge = rtl ? @"RTL" : @"LTR";
    NSString *label = entryName.length > 0
        ? [NSString stringWithFormat:@"%@ - %@", dirBadge, entryName]
        : dirBadge;

    [self.chrome updatePageIndex:self.currentPage
                      totalPages:self.cbzDoc.pageCount
                    chapterTitle:label];
    [self updateBookmarkIndicator];
    [self persistProgress];
}

- (void)restoreBaseResolutionImages {
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return;

    CGSize vp = self.scrollView.bounds.size;
    if (vp.width < 10.0 || vp.height < 10.0) return;

    self.fullResGeneration++;
    self.isShowingFullRes = NO;
    self.loadedFullResScale = 1.0;

    BOOL spread = [self isSpreadActiveForSize:vp];
    BOOL rtl = (self.settings.readingDirection == K93ReadingDirectionRTL);
    BOOL autoCrop = (self.settings.pdfCropMode == K93PDFCropModeAutoCrop);
    CGFloat scale = [UIScreen mainScreen].scale;
    if (scale < 1.0) scale = 1.0;

    /* Drop full-res bitmaps before decoding compact 1x replacements. */
    self.leftImageView.image = nil;
    self.rightImageView.image = nil;

    if (spread && self.currentPage + 1 < self.cbzDoc.pageCount) {
        CGFloat halfW = floor(vp.width * 0.5);
        CGSize slotPixels = CGSizeMake(halfW * scale, vp.height * scale);
        UIImage *firstImg = [self.cbzDoc imageForPage:self.currentPage targetPixelSize:slotPixels autoCrop:autoCrop];
        UIImage *secondImg = [self.cbzDoc imageForPage:self.currentPage + 1 targetPixelSize:slotPixels autoCrop:autoCrop];
        if (rtl) {
            self.rightImageView.image = firstImg;
            self.leftImageView.image = secondImg;
        } else {
            self.leftImageView.image = firstImg;
            self.rightImageView.image = secondImg;
        }
    } else {
        CGSize fullPixels = CGSizeMake(vp.width * scale, vp.height * scale);
        self.leftImageView.image = [self.cbzDoc imageForPage:self.currentPage targetPixelSize:fullPixels autoCrop:autoCrop];
    }
}

- (void)updateZoomResolutionForScale:(CGFloat)scale {
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return;

    if (scale <= 1.05) {
        if (self.isShowingFullRes) {
            [self restoreBaseResolutionImages];
        } else {
            self.fullResGeneration++;
        }
        return;
    }

    if (scale <= 1.5) {
        return;
    }

    if (self.isShowingFullRes && scale <= self.loadedFullResScale + 0.75) {
        return;
    }

    CGSize vp = self.scrollView.bounds.size;
    if (vp.width < 10.0 || vp.height < 10.0) return;

    BOOL spread = ([self isSpreadActiveForSize:vp] && self.currentPage + 1 < self.cbzDoc.pageCount);
    BOOL rtl = (self.settings.readingDirection == K93ReadingDirectionRTL);
    BOOL autoCrop = (self.settings.pdfCropMode == K93PDFCropModeAutoCrop);
    CGFloat screenScale = [UIScreen mainScreen].scale;
    if (screenScale < 1.0) screenScale = 1.0;

    CGFloat effZoom = MIN(scale, 3.0);
    NSInteger page = self.currentPage;
    NSUInteger gen = ++self.fullResGeneration;
    K93CBZDocument *doc = self.cbzDoc;

    CGSize targetPixels = spread
        ? CGSizeMake(floor(vp.width * 0.5) * screenScale * effZoom, vp.height * screenScale * effZoom)
        : CGSizeMake(vp.width * screenScale * effZoom, vp.height * screenScale * effZoom);
    CGFloat maxDim = spread ? 1600.0 : 2560.0;

    __weak typeof(self) weakSelf = self;
    dispatch_async(self.zoomDecodeQueue, ^{
        @autoreleasepool {
            UIImage *firstHiRes = [doc fullResImageForPage:page
                                           targetPixelSize:targetPixels
                                              maxDimension:maxDim
                                                  autoCrop:autoCrop];
            UIImage *secondHiRes = spread
                ? [doc fullResImageForPage:page + 1
                           targetPixelSize:targetPixels
                              maxDimension:maxDim
                                  autoCrop:autoCrop]
                : nil;

            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (!s) return;
                if (s.fullResGeneration != gen || s.currentPage != page || s.scrollView.zoomScale <= 1.25) {
                    return;
                }
                if (spread) {
                    if (rtl) {
                        if (firstHiRes) s.rightImageView.image = firstHiRes;
                        if (secondHiRes) s.leftImageView.image = secondHiRes;
                    } else {
                        if (firstHiRes) s.leftImageView.image = firstHiRes;
                        if (secondHiRes) s.rightImageView.image = secondHiRes;
                    }
                } else {
                    if (firstHiRes) s.leftImageView.image = firstHiRes;
                }
                s.isShowingFullRes = YES;
                s.loadedFullResScale = scale;
            });
        }
    });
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
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return;
    double progress = (double)(self.currentPage + 1) / (double)self.cbzDoc.pageCount;
    [[K93Database sharedDatabase] updateProgressForBookId:self.book.bookId
                                              currentPage:self.currentPage
                                               totalPages:self.cbzDoc.pageCount
                                           currentChapter:0
                                               charOffset:0
                                                 progress:progress];
}

- (void)goToPage:(NSInteger)pageIndex {
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(pageIndex, self.cbzDoc.pageCount - 1));
    self.currentPage = clamped;
    [self renderCurrentPagesResetZoom:YES];
}

#pragma mark - Zooming (1.0x - 4.0x with Crisp Full-Res Reload)

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == self.doubleTapRecognizer && self.chrome.isHUDVisible) {
        CGPoint pt = [touch locationInView:self.view];
        if (CGRectContainsPoint(self.chrome.topBar.frame, pt) ||
            CGRectContainsPoint(self.chrome.bottomScrubBar.frame, pt)) {
            return NO;
        }
    }
    return YES;
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)gr {
    if (self.scrollView.zoomScale > 1.05) {
        [self.scrollView setZoomScale:1.0 animated:YES];
        [self updateZoomResolutionForScale:1.0];
    } else {
        CGPoint pt = [gr locationInView:self.spreadContainer];
        CGFloat zoomScale = 2.5;
        CGSize viewSize = self.scrollView.bounds.size;
        CGSize sz = CGSizeMake(viewSize.width / zoomScale,
                               viewSize.height / zoomScale);
        CGSize contentSize = self.spreadContainer.bounds.size;
        CGFloat ox = pt.x - sz.width * 0.5;
        CGFloat oy = pt.y - sz.height * 0.5;
        if (contentSize.width > sz.width) {
            ox = MAX(0.0, MIN(ox, contentSize.width - sz.width));
        } else {
            ox = (contentSize.width - sz.width) * 0.5;
        }
        if (contentSize.height > sz.height) {
            oy = MAX(0.0, MIN(oy, contentSize.height - sz.height));
        } else {
            oy = (contentSize.height - sz.height) * 0.5;
        }
        CGRect rect = CGRectMake(ox, oy, sz.width, sz.height);
        [self.scrollView zoomToRect:rect animated:YES];
        [self updateZoomResolutionForScale:zoomScale];
    }
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    (void)scrollView;
    return self.spreadContainer;
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    CGSize boundsSize = scrollView.bounds.size;
    CGRect frameToCenter = self.spreadContainer.frame;
    frameToCenter.origin.x = (frameToCenter.size.width < boundsSize.width)
        ? (boundsSize.width - frameToCenter.size.width) * 0.5 : 0.0;
    frameToCenter.origin.y = (frameToCenter.size.height < boundsSize.height)
        ? (boundsSize.height - frameToCenter.size.height) * 0.5 : 0.0;
    self.spreadContainer.frame = frameToCenter;
}

- (void)scrollViewDidEndZooming:(UIScrollView *)scrollView withView:(UIView *)view atScale:(CGFloat)scale {
    (void)scrollView;
    (void)view;
    [self updateZoomResolutionForScale:scale];
}

#pragma mark - K93ReaderChromeDelegate

- (BOOL)readerChromeShouldHandleGestures:(K93ReaderChrome *)chrome {
    (void)chrome;
    return (self.scrollView.zoomScale <= 1.05);
}

- (void)readerChromeDidRequestPreviousPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    NSInteger step = [self pageStepForCurrentLayout];
    if (self.currentPage > 0) {
        [self goToPage:MAX(0, self.currentPage - step)];
    } else {
        [self.chrome showToastMessage:@"First page"];
    }
}

- (void)readerChromeDidRequestNextPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    NSInteger step = [self pageStepForCurrentLayout];
    if (self.cbzDoc && self.currentPage + 1 < self.cbzDoc.pageCount) {
        [self goToPage:MIN(self.cbzDoc.pageCount - 1, self.currentPage + step)];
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
    if (pageIndex >= 0 && pageIndex < (NSInteger)self.cbzDoc.entryNames.count) {
        return self.cbzDoc.entryNames[(NSUInteger)pageIndex].lastPathComponent;
    }
    return nil;
}

- (void)readerChrome:(K93ReaderChrome *)chrome didSelectThemeMode:(K93ThemeMode)themeMode {
    (void)chrome;
    self.settings.themeMode = themeMode;
    [K93Theme setSavedGlobalThemeMode:themeMode];
    [[K93Database sharedDatabase] saveSettings:self.settings];
    [self applyTheme];
}

- (void)readerChromeDidRequestGoToPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return;
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert =
        [K93ReaderChrome goToPageAlertWithCurrentPage:self.currentPage
                                           totalPages:self.cbzDoc.pageCount
                                            onConfirm:^(NSInteger pageIndex) {
            [weakSelf goToPage:pageIndex];
        }];
    [self presentViewController:alert animated:YES completion:nil];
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
    bm.excerpt = (self.currentPage < (NSInteger)self.cbzDoc.entryNames.count)
        ? self.cbzDoc.entryNames[(NSUInteger)self.currentPage].lastPathComponent : @"";
    [db addBookmark:bm];
    self.chrome.currentPageBookmarked = YES;
    [self.chrome showToastMessage:@"Bookmark added"];
}

- (void)readerChromeDidTapTOC:(K93ReaderChrome *)chrome {
    (void)chrome;
    NSMutableArray<K93TOCItem *> *pagesTOC = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.cbzDoc.entryNames.count; i++) {
        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = self.cbzDoc.entryNames[i].lastPathComponent;
        item.pageIndex = (NSInteger)i;
        item.level = 0;
        [pagesTOC addObject:item];
    }

    K93Database *db = [K93Database sharedDatabase];
    K93TOCBookmarksViewController *tocVC =
        [[K93TOCBookmarksViewController alloc] initWithTOCItems:pagesTOC
                                                      bookmarks:[db bookmarksForBookId:self.book.bookId]
                                                     highlights:[db highlightsForBookId:self.book.bookId]
                                                  searchEnabled:NO];
    tocVC.theme = [K93Theme themeForMode:self.settings.themeMode];
    tocVC.currentPageIndex = self.currentPage;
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
                                                                    mode:K93SettingsPanelModeCBZ];
    panel.showProgressBar = self.chrome.showProgressBar;
    __weak typeof(self) weakSelf = self;
    panel.onProgressBarChanged = ^(BOOL showProgressBar) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.chrome.showProgressBar = showProgressBar;
        [[NSUserDefaults standardUserDefaults] setBool:showProgressBar forKey:kK93CBZShowProgressBarKey];
    };
    panel.onSettingsChanged = ^(K93BookSettings *updated) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        BOOL layoutChanged = (s.settings.readingDirection != updated.readingDirection ||
                              s.settings.twoPageSpread != updated.twoPageSpread ||
                              s.settings.pdfCropMode != updated.pdfCropMode ||
                              s.settings.showFooter != updated.showFooter);
        s.settings = updated;
        s.chrome.footerVisible = updated.showFooter;
        s.chrome.rightToLeft = (updated.readingDirection == K93ReadingDirectionRTL);
        [[K93Database sharedDatabase] saveSettings:updated];
        [s applyTheme];
        if (layoutChanged) {
            [s.view setNeedsLayout];
            [s renderCurrentPagesResetZoom:YES];
        }
    };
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
        if (!s || !s.cbzDoc || s.cbzDoc.pageCount <= 0) return;
        double pct = (double)(s.currentPage + 1) / (double)s.cbzDoc.pageCount;
        [sync pushProgressForFileAtPath:s.book.filePath
                         progressString:[NSString stringWithFormat:@"%ld", (long)(s.currentPage + 1)]
                             percentage:pct
                             completion:^(BOOL ok, NSError * _Nullable err) {
            [s.chrome showToastMessage:(ok ? @"Sync pushed" : (err.localizedDescription ?: @"Sync failed"))];
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Pull Progress" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.cbzDoc || s.cbzDoc.pageCount <= 0) return;
        [sync pullProgressForFileAtPath:s.book.filePath completion:^(K93KoSyncProgress * _Nullable remote, NSError * _Nullable err) {
            if (err || !remote) {
                [s.chrome showToastMessage:(err.localizedDescription ?: @"No remote progress")];
                return;
            }
            NSInteger target = (NSInteger)llround(remote.percentage * (double)(s.cbzDoc.pageCount - 1));
            [s goToPage:target];
            [s.chrome showToastMessage:[NSString stringWithFormat:@"Pulled %.0f%%", remote.percentage * 100.0]];
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.chrome.topBar;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetWidth(self.view.bounds) - 60.0, 44.0, 44.0, 20.0);
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
