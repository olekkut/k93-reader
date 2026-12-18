#import "K93CBZReaderViewController.h"
#import "K93CBZDocument.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93ReaderChrome.h"
#import "K93SettingsPanel.h"
#import "K93LineGuideOverlayView.h"
#import "K93PageStageController.h"
#import "K93OverlayViewController.h"
#import "K93TOCBookmarksViewController.h"
#import "K93BookDetailsViewController.h"
#import "K93AudioPlayerViewController.h"
#import "K93MemoryCoordinator.h"
#import "K93ReaderTelemetry.h"
#import "K93KoSyncClient.h"
#import "K93ModuleRegistry.h"

#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static NSString * const kK93CBZShowProgressBarKey = @"K93PrefShowProgressBar";
static const CGFloat kK93CBZMaxViewportPixels = 1024.0;

/*
 * Strict 1x iPad 2 viewport ImageIO decode (iOS 8.4.1 safe, no iOS 9+ subsample API).
 * Uses CGImageSourceCreateThumbnailAtIndex with kCGImageSourceShouldCache: NO,
 * kCGImageSourceShouldCacheImmediately: YES, and kCGImageSourceCreateThumbnailWithTransform: YES.
 */
static UIImage * _Nullable k93_cbzDecode1xViewportImage(NSData * _Nullable rawData, CGFloat maxPixelSize) {
    if (rawData.length == 0) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)rawData, NULL);
    if (src == NULL) return nil;

    CGFloat clampedMax = fmin(kK93CBZMaxViewportPixels, fmax(128.0, ceil(maxPixelSize)));
    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCache: @NO,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @((NSInteger)clampedMax)
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (cgImg == NULL) return nil;

    UIImage *img = [UIImage imageWithCGImage:cgImg scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(cgImg);
    return img;
}

#pragma mark - 3-Slot Recycled CBZ Page Slot View

@interface K93CBZPageSlotView : UIView <UIScrollViewDelegate>
@property (nonatomic, strong) UIScrollView *zoomScrollView;
@property (nonatomic, strong) UIView *spreadContainer;
@property (nonatomic, strong) UIImageView *leftImageView;
@property (nonatomic, strong) UIImageView *rightImageView;
@property (nonatomic, assign) NSInteger boundSlotIndex;
@property (nonatomic, assign) NSInteger boundFirstPageIndex;
@property (nonatomic, assign) BOOL isSpread;
@property (nonatomic, assign) BOOL isShowingFullRes;
@property (nonatomic, assign) CGFloat loadedFullResScale;
@property (nonatomic, copy, nullable) void (^onZoomScaleChanged)(K93CBZPageSlotView *slot, CGFloat scale);
@end

@implementation K93CBZPageSlotView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _boundSlotIndex = -1;
        _boundFirstPageIndex = -1;
        _loadedFullResScale = 1.0;

        _zoomScrollView = [[UIScrollView alloc] initWithFrame:self.bounds];
        _zoomScrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _zoomScrollView.delegate = self;
        _zoomScrollView.minimumZoomScale = 1.0;
        _zoomScrollView.maximumZoomScale = 4.0;
        _zoomScrollView.bouncesZoom = YES;
        _zoomScrollView.showsHorizontalScrollIndicator = NO;
        _zoomScrollView.showsVerticalScrollIndicator = NO;
        [self addSubview:_zoomScrollView];

        _spreadContainer = [[UIView alloc] initWithFrame:_zoomScrollView.bounds];
        [_zoomScrollView addSubview:_spreadContainer];

        _leftImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _leftImageView.contentMode = UIViewContentModeScaleAspectFit;
        [_spreadContainer addSubview:_leftImageView];

        _rightImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _rightImageView.contentMode = UIViewContentModeScaleAspectFit;
        [_spreadContainer addSubview:_rightImageView];
    }
    return self;
}

- (void)dealloc {
    _zoomScrollView.delegate = nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.zoomScrollView.zoomScale <= 1.01) {
        CGSize vp = self.zoomScrollView.bounds.size;
        self.spreadContainer.frame = CGRectMake(0.0, 0.0, vp.width, vp.height);
        self.zoomScrollView.contentSize = vp;
        if (self.isSpread) {
            CGFloat halfW = floor(vp.width * 0.5);
            self.leftImageView.frame = CGRectMake(0.0, 0.0, halfW, vp.height);
            self.rightImageView.frame = CGRectMake(halfW, 0.0, vp.width - halfW, vp.height);
            self.rightImageView.hidden = NO;
        } else {
            self.leftImageView.frame = CGRectMake(0.0, 0.0, vp.width, vp.height);
            self.rightImageView.hidden = YES;
        }
    }
}

- (void)resetAndClear {
    if (self.zoomScrollView.zoomScale != 1.0) {
        self.zoomScrollView.zoomScale = 1.0;
    }
    self.zoomScrollView.contentOffset = CGPointZero;
    self.leftImageView.image = nil;
    self.rightImageView.image = nil;
    self.isShowingFullRes = NO;
    self.loadedFullResScale = 1.0;
    self.boundSlotIndex = -1;
    self.boundFirstPageIndex = -1;
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    (void)scrollView;
    return self.spreadContainer;
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    CGSize boundsSize = scrollView.bounds.size;
    CGRect f = self.spreadContainer.frame;
    f.origin.x = (f.size.width < boundsSize.width) ? (boundsSize.width - f.size.width) * 0.5 : 0.0;
    f.origin.y = (f.size.height < boundsSize.height) ? (boundsSize.height - f.size.height) * 0.5 : 0.0;
    self.spreadContainer.frame = f;
}

- (void)scrollViewDidEndZooming:(UIScrollView *)scrollView withView:(UIView *)view atScale:(CGFloat)scale {
    (void)scrollView;
    (void)view;
    if (self.onZoomScaleChanged) {
        self.onZoomScaleChanged(self, scale);
    }
}

@end

#pragma mark - K93CBZReaderViewController

@interface K93CBZReaderViewController () <UIGestureRecognizerDelegate,
                                          K93ReaderChromeDelegate,
                                          K93PageStageDataSource,
                                          K93PageStageDelegate>
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, strong, nullable) K93CBZDocument *cbzDoc;
@property (nonatomic, strong) K93PageStageController *pageStage;
@property (nonatomic, strong) K93LineGuideOverlayView *lineGuideOverlay;
@property (nonatomic, strong) UITapGestureRecognizer *doubleTapRecognizer;
@property (nonatomic, strong) K93ReaderChrome *chrome;
@property (nonatomic, weak, nullable) K93SettingsPanel *activeSettingsPanel;
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, strong) dispatch_queue_t zoomDecodeQueue;
@property (nonatomic, assign) NSUInteger fullResGeneration;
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

    [[K93MemoryCoordinator sharedCoordinator] notifyDidEnterReader];

    self.settings = [[K93Database sharedDatabase] settingsForBookId:self.book.bookId];
    if (!self.settings) {
        self.settings = [K93BookSettings defaultSettingsForBookId:self.book.bookId];
    }

    double openT0 = CACurrentMediaTime();
    self.cbzDoc = [[K93CBZDocument alloc] initWithFilePath:self.book.filePath];
    double openMs = (CACurrentMediaTime() - openT0) * 1000.0;
    if (self.cbzDoc && self.cbzDoc.pageCount > 0) {
        if (self.currentPage >= self.cbzDoc.pageCount) {
            self.currentPage = self.cbzDoc.pageCount - 1;
        }
        [K93ReaderTelemetry recordBookOpenFormat:@"CBZ"
                                           title:self.book.title
                                   fileSizeBytes:self.book.fileSize
                                       pageCount:self.cbzDoc.pageCount
                                      durationMs:openMs
                                        cacheHit:NO
                                           error:nil];
    } else {
        self.currentPage = 0;
        NSError *openErr = [NSError errorWithDomain:@"org.olekkut.k93reader.cbz"
                                               code:-1
                                           userInfo:@{NSLocalizedDescriptionKey: @"Unable to open CBZ comic archive."}];
        [K93ReaderTelemetry recordBookOpenFormat:@"CBZ"
                                           title:self.book.title
                                   fileSizeBytes:self.book.fileSize
                                       pageCount:0
                                      durationMs:openMs
                                        cacheHit:NO
                                           error:openErr];
    }

    self.zoomDecodeQueue = dispatch_queue_create("org.olekkut.k93reader.cbz.zoom", DISPATCH_QUEUE_SERIAL);

    self.pageStage = [[K93PageStageController alloc] initWithFrame:self.view.bounds];
    self.pageStage.dataSource = self;
    self.pageStage.delegate = self;
    self.pageStage.turnMode = [K93PageStageController savedPageTurnMode];
    self.pageStage.rightToLeft = (self.settings.readingDirection == K93ReadingDirectionRTL);
    self.pageStage.verticalPageGap = 12.0;
    [self.view addSubview:self.pageStage.stageView];

    self.doubleTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    self.doubleTapRecognizer.numberOfTapsRequired = 2;
    self.doubleTapRecognizer.delegate = self;
    [self.pageStage.stageView addGestureRecognizer:self.doubleTapRecognizer];

    self.lineGuideOverlay = [[K93LineGuideOverlayView alloc] initWithFrame:self.view.bounds];
    [self.lineGuideOverlay setLineHeight:27.0 stepHeight:28.0];
    self.lineGuideOverlay.level = [K93LineGuideOverlayView savedLineGuideLevel];
    [self.view addSubview:self.lineGuideOverlay];

    self.chrome = [[K93ReaderChrome alloc] init];
    self.chrome.delegate = self;
    self.chrome.presenterViewController = self;
    self.chrome.footerVisible = self.settings.showFooter;
    NSNumber *pbPref = [[NSUserDefaults standardUserDefaults] objectForKey:kK93CBZShowProgressBarKey];
    self.chrome.showProgressBar = pbPref ? [pbPref boolValue] : YES;
    self.chrome.rightToLeft = (self.settings.readingDirection == K93ReadingDirectionRTL);
    self.chrome.horizontalSwipesEnabled = (self.pageStage.turnMode == K93PageTurnModeInstant);
    self.chrome.lineGuideLevel = self.lineGuideOverlay.level;
    self.chrome.showHighlightButton = NO;
    self.chrome.showSearchButton = NO;
    self.chrome.showDictionaryButton = NO;
    self.chrome.showDocumentTools = NO;
    self.chrome.showSyncButton = [[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdKoSync];
    self.chrome.showAudioButton = ([self pairedAudiobookForCurrentBook] != nil);
    [self.chrome attachToView:self.view];
    [self.chrome setBookTitle:(self.book.title.length > 0 ? self.book.title : self.book.fileName)];

    if (self.chrome.tapRecognizer) {
        [self.chrome.tapRecognizer requireGestureRecognizerToFail:self.doubleTapRecognizer];
    }

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(handleEvictPageCacheNotification:)
               name:K93MemoryCoordinatorEvictPageCacheNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleResetTiledZoomNotification:)
               name:K93MemoryCoordinatorResetTiledZoomNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handlePageTurnModeChanged:)
               name:K93PageTurnModeDidChangeNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleLineGuideLevelChanged:)
               name:K93LineGuideLevelDidChangeNotification
             object:nil];

    [self applyTheme];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    self.chrome.showAudioButton = ([self pairedAudiobookForCurrentBook] != nil);
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self persistProgress];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) {
        self.fullResGeneration++;
        [self.pageStage evictAllSlots];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    self.fullResGeneration++;
    [self.pageStage evictAllSlots];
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
    [self.pageStage evictNonCurrentSlotsForMemoryWarning];
    K93CBZPageSlotView *active = [self activeSlotView];
    if (active && active.isShowingFullRes && active.zoomScrollView.zoomScale <= 1.05) {
        [self bindCBZSlot:active toStageIndex:[self stageIndexForPageIndex:self.currentPage]];
    }
}

- (void)handleEvictPageCacheNotification:(NSNotification *)note {
    (void)note;
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleEvictPageCacheNotification:nil];
        });
        return;
    }
    self.fullResGeneration++;
    [self.cbzDoc clearCache];
    [self.pageStage evictNonCurrentSlotsForMemoryWarning];
    K93CBZPageSlotView *active = [self activeSlotView];
    if (active && active.isShowingFullRes && active.zoomScrollView.zoomScale <= 1.05) {
        [self bindCBZSlot:active toStageIndex:[self stageIndexForPageIndex:self.currentPage]];
    }
}

- (void)handleResetTiledZoomNotification:(NSNotification *)note {
    (void)note;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.fullResGeneration++;
        [s.cbzDoc clearCache];
        K93CBZPageSlotView *active = [s activeSlotView];
        if (active && active.zoomScrollView.zoomScale > 1.01) {
            [active.zoomScrollView setZoomScale:1.0 animated:NO];
        }
        if (active && active.isShowingFullRes) {
            [s bindCBZSlot:active toStageIndex:[s stageIndexForPageIndex:s.currentPage]];
        }
        [s syncInteractiveScrollForActiveZoom];
    });
}

- (void)handlePageTurnModeChanged:(NSNotification *)note {
    (void)note;
    K93PageTurnMode mode = [K93PageStageController savedPageTurnMode];
    if (self.pageStage.turnMode != mode) {
        self.pageStage.turnMode = mode;
        self.chrome.horizontalSwipesEnabled = (mode == K93PageTurnModeInstant);
        [self.pageStage reloadDataAndGoToPage:[self stageIndexForPageIndex:self.currentPage]];
        [self syncInteractiveScrollForActiveZoom];
        [self updateChromeForCurrentPage];
    }
}

- (void)handleLineGuideLevelChanged:(NSNotification *)note {
    (void)note;
    K93LineGuideLevel lvl = [K93LineGuideOverlayView savedLineGuideLevel];
    self.lineGuideOverlay.level = lvl;
    self.chrome.lineGuideLevel = lvl;
}

#pragma mark - Spread & Slot Index Mapping

- (BOOL)isSpreadActiveForSize:(CGSize)size {
    return (self.settings.twoPageSpread &&
            size.width > size.height &&
            self.cbzDoc.pageCount > 1 &&
            self.pageStage.turnMode != K93PageTurnModeScroll);
}

- (NSInteger)pageStepForCurrentLayout {
    return [self isSpreadActiveForSize:self.pageStage.stageView.bounds.size] ? 2 : 1;
}

- (NSInteger)stageIndexForPageIndex:(NSInteger)pageIndex {
    NSInteger step = [self pageStepForCurrentLayout];
    return MAX(0, pageIndex / step);
}

- (NSInteger)firstPageIndexForStageIndex:(NSInteger)stageIndex {
    NSInteger step = [self pageStepForCurrentLayout];
    return MAX(0, stageIndex * step);
}

- (nullable K93CBZPageSlotView *)activeSlotView {
    UIView *v = [self.pageStage currentPageView];
    return [v isKindOfClass:[K93CBZPageSlotView class]] ? (K93CBZPageSlotView *)v : nil;
}

- (void)syncInteractiveScrollForActiveZoom {
    K93CBZPageSlotView *active = [self activeSlotView];
    BOOL zoomed = (active != nil && active.zoomScrollView.zoomScale > 1.05);
    self.pageStage.interactiveScrollEnabled = !zoomed;
}

- (nullable K93Book *)pairedAudiobookForCurrentBook {
    if (self.book.bookId <= 0) return nil;
    K93Database *db = [K93Database sharedDatabase];
    int64_t audioId = [db pairedAudioBookIdForBookId:self.book.bookId];
    if (audioId <= 0) return nil;
    K93Book *ab = [db bookForId:audioId];
    if (ab && ab.filePath.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:ab.filePath]) {
        return ab;
    }
    return nil;
}

#pragma mark - Layout & Theme

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat footerH = self.settings.showFooter ? 24.0 : 0.0;
    CGRect contentFrame = CGRectMake(0.0, 0.0, floor(CGRectGetWidth(bounds)), MAX(100.0, floor(CGRectGetHeight(bounds) - footerH)));

    [self.pageStage layoutInFrame:contentFrame];
    self.lineGuideOverlay.frame = contentFrame;
    [self.chrome layoutInBounds:bounds];

    if (!CGSizeEqualToSize(self.lastViewportSize, contentFrame.size)) {
        self.lastViewportSize = contentFrame.size;
        [self.pageStage reloadDataAndGoToPage:[self stageIndexForPageIndex:self.currentPage]];
        [self updateChromeForCurrentPage];
    }
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.backgroundColor;
    [self.pageStage applyTheme:theme];
    [self.lineGuideOverlay applyTheme:theme];
    [self.chrome applyTheme:theme];
    for (UIView *v in [self.pageStage residentPageViews]) {
        if ([v isKindOfClass:[K93CBZPageSlotView class]]) {
            K93CBZPageSlotView *slot = (K93CBZPageSlotView *)v;
            slot.backgroundColor = theme.backgroundColor;
            slot.zoomScrollView.backgroundColor = theme.backgroundColor;
            slot.spreadContainer.backgroundColor = theme.backgroundColor;
        }
    }
    [self setNeedsStatusBarAppearanceUpdate];
}

#pragma mark - 1x ImageIO Decoding & 3-Slot Binding

- (nullable UIImage *)decode1xPageAtIndex:(NSInteger)pageIndex maxDimension:(CGFloat)maxDim autoCrop:(BOOL)autoCrop {
    if (!self.cbzDoc || pageIndex < 0 || pageIndex >= self.cbzDoc.pageCount) return nil;
    CGFloat cappedDim = fmin(kK93CBZMaxViewportPixels, fmax(128.0, maxDim));
    if (autoCrop) {
        return [self.cbzDoc imageForPage:pageIndex
                         targetPixelSize:CGSizeMake(cappedDim, cappedDim)
                                autoCrop:YES];
    }
    NSData *raw = [self.cbzDoc rawImageDataForPage:pageIndex];
    return k93_cbzDecode1xViewportImage(raw, cappedDim);
}

- (void)bindCBZSlot:(K93CBZPageSlotView *)slot toStageIndex:(NSInteger)stageIndex {
    if (!slot || !self.cbzDoc || self.cbzDoc.pageCount <= 0) return;

    CGSize vp = slot.bounds.size;
    if (vp.width < 10.0 || vp.height < 10.0) {
        vp = self.pageStage.stageView.bounds.size;
    }
    if (vp.width < 10.0 || vp.height < 10.0) return;

    NSInteger firstPage = [self firstPageIndexForStageIndex:stageIndex];
    if (firstPage >= self.cbzDoc.pageCount) {
        firstPage = self.cbzDoc.pageCount - 1;
    }

    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    slot.backgroundColor = theme.backgroundColor;
    slot.zoomScrollView.backgroundColor = theme.backgroundColor;
    slot.spreadContainer.backgroundColor = theme.backgroundColor;

    [slot resetAndClear];
    slot.boundSlotIndex = stageIndex;
    slot.boundFirstPageIndex = firstPage;

    BOOL spread = ([self isSpreadActiveForSize:vp] && firstPage + 1 < self.cbzDoc.pageCount);
    BOOL rtl = (self.settings.readingDirection == K93ReadingDirectionRTL);
    BOOL autoCrop = (self.settings.pdfCropMode == K93PDFCropModeAutoCrop);
    slot.isSpread = spread;

    slot.spreadContainer.frame = CGRectMake(0.0, 0.0, vp.width, vp.height);
    slot.zoomScrollView.contentSize = vp;
    slot.zoomScrollView.contentOffset = CGPointZero;

    if (spread) {
        CGFloat halfW = floor(vp.width * 0.5);
        slot.leftImageView.frame = CGRectMake(0.0, 0.0, halfW, vp.height);
        slot.rightImageView.frame = CGRectMake(halfW, 0.0, vp.width - halfW, vp.height);
        slot.rightImageView.hidden = NO;

        CGFloat slotMaxDim = fmin(kK93CBZMaxViewportPixels, fmax(halfW, vp.height));
        UIImage *firstImg = [self decode1xPageAtIndex:firstPage maxDimension:slotMaxDim autoCrop:autoCrop];
        UIImage *secondImg = [self decode1xPageAtIndex:firstPage + 1 maxDimension:slotMaxDim autoCrop:autoCrop];
        if (rtl) {
            slot.rightImageView.image = firstImg;
            slot.leftImageView.image = secondImg;
        } else {
            slot.leftImageView.image = firstImg;
            slot.rightImageView.image = secondImg;
        }
    } else {
        slot.leftImageView.frame = CGRectMake(0.0, 0.0, vp.width, vp.height);
        slot.rightImageView.hidden = YES;
        slot.rightImageView.image = nil;

        CGFloat maxDim = fmin(kK93CBZMaxViewportPixels, fmax(vp.width, vp.height));
        slot.leftImageView.image = [self decode1xPageAtIndex:firstPage maxDimension:maxDim autoCrop:autoCrop];
    }
}

- (void)updateZoomResolutionForSlot:(K93CBZPageSlotView *)slot scale:(CGFloat)scale {
    [self syncInteractiveScrollForActiveZoom];
    if (!slot || !self.cbzDoc || self.cbzDoc.pageCount <= 0) return;

    if (scale <= 1.05) {
        if (slot.isShowingFullRes) {
            [self bindCBZSlot:slot toStageIndex:slot.boundSlotIndex];
        } else {
            self.fullResGeneration++;
        }
        return;
    }

    if (scale <= 1.5) return;
    if (slot.isShowingFullRes && scale <= slot.loadedFullResScale + 0.75) return;

    CGSize vp = slot.zoomScrollView.bounds.size;
    if (vp.width < 10.0 || vp.height < 10.0) return;

    BOOL spread = (slot.isSpread && slot.boundFirstPageIndex + 1 < self.cbzDoc.pageCount);
    BOOL rtl = (self.settings.readingDirection == K93ReadingDirectionRTL);
    BOOL autoCrop = (self.settings.pdfCropMode == K93PDFCropModeAutoCrop);
    CGFloat effZoom = fmin(scale, 2.5);
    NSInteger page = slot.boundFirstPageIndex;
    NSUInteger gen = ++self.fullResGeneration;
    K93CBZDocument *doc = self.cbzDoc;

    CGSize targetPixels = spread
        ? CGSizeMake(floor(vp.width * 0.5) * effZoom, vp.height * effZoom)
        : CGSizeMake(vp.width * effZoom, vp.height * effZoom);
    CGFloat maxDim = spread ? 1400.0 : 2048.0;

    __weak typeof(self) weakSelf = self;
    __weak K93CBZPageSlotView *weakSlot = slot;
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
                __strong K93CBZPageSlotView *stSlot = weakSlot;
                if (!s || !stSlot) return;
                if (s.fullResGeneration != gen ||
                    stSlot.boundFirstPageIndex != page ||
                    stSlot.zoomScrollView.zoomScale <= 1.25) {
                    return;
                }
                if (spread) {
                    if (rtl) {
                        if (firstHiRes) stSlot.rightImageView.image = firstHiRes;
                        if (secondHiRes) stSlot.leftImageView.image = secondHiRes;
                    } else {
                        if (firstHiRes) stSlot.leftImageView.image = firstHiRes;
                        if (secondHiRes) stSlot.rightImageView.image = secondHiRes;
                    }
                } else {
                    if (firstHiRes) stSlot.leftImageView.image = firstHiRes;
                }
                stSlot.isShowingFullRes = YES;
                stSlot.loadedFullResScale = scale;
            });
        }
    });
}

#pragma mark - K93PageStageDataSource & Delegate

- (NSInteger)numberOfPagesInPageStage:(K93PageStageController *)stage {
    (void)stage;
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return 0;
    NSInteger step = [self pageStepForCurrentLayout];
    return (self.cbzDoc.pageCount + step - 1) / step;
}

- (UIView *)pageStage:(K93PageStageController *)stage createPageViewForSlot:(NSInteger)slotIndex {
    (void)slotIndex;
    K93CBZPageSlotView *slot = [[K93CBZPageSlotView alloc] initWithFrame:stage.stageView.bounds];
    __weak typeof(self) weakSelf = self;
    slot.onZoomScaleChanged = ^(K93CBZPageSlotView *s, CGFloat scale) {
        [weakSelf updateZoomResolutionForSlot:s scale:scale];
    };
    return slot;
}

- (void)pageStage:(K93PageStageController *)stage bindPageView:(UIView *)pageView toPageIndex:(NSInteger)pageIndex {
    (void)stage;
    if (![pageView isKindOfClass:[K93CBZPageSlotView class]]) return;
    [self bindCBZSlot:(K93CBZPageSlotView *)pageView toStageIndex:pageIndex];
}

- (void)pageStage:(K93PageStageController *)stage unbindPageView:(UIView *)pageView fromPageIndex:(NSInteger)pageIndex {
    (void)stage;
    (void)pageIndex;
    if (![pageView isKindOfClass:[K93CBZPageSlotView class]]) return;
    [(K93CBZPageSlotView *)pageView resetAndClear];
}

- (void)pageStage:(K93PageStageController *)stage didChangeCurrentPageIndex:(NSInteger)pageIndex {
    (void)stage;
    NSInteger docPage = [self firstPageIndexForStageIndex:pageIndex];
    if (self.cbzDoc && self.cbzDoc.pageCount > 0) {
        docPage = MAX(0, MIN(docPage, self.cbzDoc.pageCount - 1));
    }
    self.currentPage = docPage;
    self.fullResGeneration++;
    [self syncInteractiveScrollForActiveZoom];
    [self updateChromeForCurrentPage];
    [self persistProgress];
}

#pragma mark - Chrome & Persistence

- (void)updateChromeForCurrentPage {
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return;
    BOOL rtl = (self.settings.readingDirection == K93ReadingDirectionRTL);
    self.chrome.rightToLeft = rtl;

    NSString *entryName = (self.currentPage < (NSInteger)self.cbzDoc.entryNames.count)
        ? self.cbzDoc.entryNames[(NSUInteger)self.currentPage].lastPathComponent
        : @"";
    NSString *dirBadge = rtl ? @"RTL" : @"LTR";
    NSString *label = entryName.length > 0
        ? [NSString stringWithFormat:@"%@ | %@", dirBadge, entryName]
        : dirBadge;

    [self.chrome updatePageIndex:self.currentPage
                      totalPages:self.cbzDoc.pageCount
                    chapterTitle:label];
    [self updateBookmarkIndicator];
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

- (void)goToPage:(NSInteger)pageIndex animated:(BOOL)animated {
    if (!self.cbzDoc || self.cbzDoc.pageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(pageIndex, self.cbzDoc.pageCount - 1));
    self.currentPage = clamped;
    self.fullResGeneration++;
    [self.pageStage goToPageIndex:[self stageIndexForPageIndex:clamped] animated:animated];
    [self syncInteractiveScrollForActiveZoom];
    [self updateChromeForCurrentPage];
    [self persistProgress];
}

#pragma mark - Double-Tap Zoom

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
    K93CBZPageSlotView *slot = [self activeSlotView];
    if (!slot) return;
    UIScrollView *sv = slot.zoomScrollView;
    if (sv.zoomScale > 1.05) {
        [sv setZoomScale:1.0 animated:YES];
        [self updateZoomResolutionForSlot:slot scale:1.0];
    } else {
        CGPoint pt = [gr locationInView:slot.spreadContainer];
        CGFloat zoomScale = 2.5;
        CGSize viewSize = sv.bounds.size;
        CGSize sz = CGSizeMake(viewSize.width / zoomScale, viewSize.height / zoomScale);
        CGSize contentSize = slot.spreadContainer.bounds.size;
        CGFloat ox = pt.x - sz.width * 0.5;
        CGFloat oy = pt.y - sz.height * 0.5;
        ox = (contentSize.width > sz.width)
            ? MAX(0.0, MIN(ox, contentSize.width - sz.width))
            : (contentSize.width - sz.width) * 0.5;
        oy = (contentSize.height > sz.height)
            ? MAX(0.0, MIN(oy, contentSize.height - sz.height))
            : (contentSize.height - sz.height) * 0.5;
        [sv zoomToRect:CGRectMake(ox, oy, sz.width, sz.height) animated:YES];
        [self updateZoomResolutionForSlot:slot scale:zoomScale];
    }
}

#pragma mark - K93ReaderChromeDelegate

- (BOOL)readerChromeShouldHandleGestures:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93CBZPageSlotView *slot = [self activeSlotView];
    return (!slot || slot.zoomScrollView.zoomScale <= 1.05);
}

- (void)readerChromeDidRequestPreviousPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    NSInteger step = [self pageStepForCurrentLayout];
    if (self.currentPage > 0) {
        BOOL anim = (self.pageStage.turnMode == K93PageTurnModeSlide);
        [self goToPage:MAX(0, self.currentPage - step) animated:anim];
    } else {
        [self.chrome showToastMessage:@"First page"];
    }
}

- (void)readerChromeDidRequestNextPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    NSInteger step = [self pageStepForCurrentLayout];
    if (self.cbzDoc && self.currentPage + 1 < self.cbzDoc.pageCount) {
        BOOL anim = (self.pageStage.turnMode == K93PageTurnModeSlide);
        [self goToPage:MIN(self.cbzDoc.pageCount - 1, self.currentPage + step) animated:anim];
    } else {
        [self.chrome showToastMessage:@"Last page"];
    }
}

- (void)readerChrome:(K93ReaderChrome *)chrome didScrubToPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    [self goToPage:pageIndex animated:NO];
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
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    __weak typeof(self) weakSelf = self;
    [K93ReaderChrome presentGoToPagePromptFrom:self
                                   currentPage:self.currentPage
                                    totalPages:self.cbzDoc.pageCount
                                         theme:theme
                                     onConfirm:^(NSInteger pageIndex) {
        [weakSelf goToPage:pageIndex animated:NO];
    }];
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
        if (item.pageIndex >= 0) [weakSelf goToPage:item.pageIndex animated:NO];
    };
    tocVC.onSelectBookmark = ^(K93Bookmark *bm) {
        [weakSelf goToPage:bm.pageIndex animated:NO];
    };
    tocVC.onDeleteBookmark = ^(K93Bookmark *bm) {
        [[K93Database sharedDatabase] deleteBookmarkWithId:bm.bookmarkId];
        [weakSelf updateBookmarkIndicator];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:tocVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)readerChromeDidTapLineGuide:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    CGRect anchor = [self.chrome moreButtonRectInHostView];
    __weak typeof(self) weakSelf = self;
    [K93LineGuideOverlayView presentLevelMenuFrom:self
                                     currentLevel:self.lineGuideOverlay.level
                                       sourceView:self.view
                                       sourceRect:anchor
                                            theme:theme
                                         onSelect:^(K93LineGuideLevel level) {
        [K93LineGuideOverlayView setSavedLineGuideLevel:level];
        weakSelf.lineGuideOverlay.level = level;
        weakSelf.chrome.lineGuideLevel = level;
    }];
}

- (void)readerChromeDidTapBookDetails:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93Book *fresh = [[K93Database sharedDatabase] bookForId:self.book.bookId] ?: self.book;
    K93BookDetailsViewController *vc = [[K93BookDetailsViewController alloc] initWithBook:fresh
                                                                               coverImage:nil
                                                                                    theme:[K93Theme themeForMode:self.settings.themeMode]];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)readerChromeDidTapAudio:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93Book *audioBook = [self pairedAudiobookForCurrentBook];
    if (!audioBook) return;
    [[K93MemoryCoordinator sharedCoordinator] notifyDidPresentLightweightModal];
    UINavigationController *nav = [K93AudioPlayerViewController modalSheetNavigationControllerForBook:audioBook];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)readerChromeDidTapSettings:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.activeSettingsPanel && self.activeSettingsPanel.presentingViewController != nil) {
        [self.activeSettingsPanel dismissFloatingCardAnimated:YES];
        self.activeSettingsPanel = nil;
        return;
    }

    K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:self.settings
                                                                    mode:K93SettingsPanelModeCBZ];
    panel.showProgressBar = self.chrome.showProgressBar;
    panel.pageTurnMode = self.pageStage.turnMode;
    panel.lineGuideLevel = self.lineGuideOverlay.level;
    panel.tapProfile = self.chrome.tapProfile;
    panel.rightEdgeGesture = self.chrome.rightEdgeGesture;

    __weak typeof(self) weakSelf = self;
    panel.onProgressBarChanged = ^(BOOL showProgressBar) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.chrome.showProgressBar = showProgressBar;
        [[NSUserDefaults standardUserDefaults] setBool:showProgressBar forKey:kK93CBZShowProgressBarKey];
    };
    panel.onPageTurnModeChanged = ^(K93PageTurnMode mode) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [K93PageStageController setSavedPageTurnMode:mode];
        s.pageStage.turnMode = mode;
        s.chrome.horizontalSwipesEnabled = (mode == K93PageTurnModeInstant);
        [s.pageStage reloadDataAndGoToPage:[s stageIndexForPageIndex:s.currentPage]];
        [s syncInteractiveScrollForActiveZoom];
    };
    panel.onLineGuideLevelChanged = ^(K93LineGuideLevel level) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [K93LineGuideOverlayView setSavedLineGuideLevel:level];
        s.lineGuideOverlay.level = level;
        s.chrome.lineGuideLevel = level;
    };
    panel.onTapProfileChanged = ^(K93TapProfile profile) {
        [K93ReaderChrome setSavedTapProfile:profile];
        weakSelf.chrome.tapProfile = profile;
    };
    panel.onRightEdgeGestureChanged = ^(K93RightEdgeGesture mode) {
        [K93ReaderChrome setSavedRightEdgeGesture:mode];
        weakSelf.chrome.rightEdgeGesture = mode;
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
        s.pageStage.rightToLeft = (updated.readingDirection == K93ReadingDirectionRTL);
        [[K93Database sharedDatabase] saveSettings:updated];
        [K93Theme setSavedGlobalThemeMode:updated.themeMode];
        [s applyTheme];
        if (layoutChanged) {
            [s.view setNeedsLayout];
            [s.pageStage reloadDataAndGoToPage:[s stageIndexForPageIndex:s.currentPage]];
            [s updateChromeForCurrentPage];
        }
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

    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    __weak typeof(self) weakSelf = self;
    NSArray<K93MenuAction *> *actions = @[
        [K93MenuAction actionWithTitle:@"Push Progress" style:K93MenuActionStyleDefault handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || !s.cbzDoc || s.cbzDoc.pageCount <= 0) return;
            double pct = (double)(s.currentPage + 1) / (double)s.cbzDoc.pageCount;
            [sync pushProgressForFileAtPath:s.book.filePath
                             progressString:[NSString stringWithFormat:@"%ld", (long)(s.currentPage + 1)]
                                 percentage:pct
                                 completion:^(BOOL ok, NSError * _Nullable err) {
                [s.chrome showToastMessage:(ok ? @"Sync pushed" : (err.localizedDescription ?: @"Sync failed"))];
            }];
        }],
        [K93MenuAction actionWithTitle:@"Pull Progress" style:K93MenuActionStyleDefault handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || !s.cbzDoc || s.cbzDoc.pageCount <= 0) return;
            [sync pullProgressForFileAtPath:s.book.filePath completion:^(K93KoSyncProgress * _Nullable remote, NSError * _Nullable err) {
                if (err || !remote) {
                    [s.chrome showToastMessage:(err.localizedDescription ?: @"No remote progress")];
                    return;
                }
                NSInteger target = (NSInteger)llround(remote.percentage * (double)(s.cbzDoc.pageCount - 1));
                [s goToPage:target animated:NO];
                [s.chrome showToastMessage:[NSString stringWithFormat:@"Pulled %.0f%%", remote.percentage * 100.0]];
            }];
        }],
        [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]
    ];

    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"KOReader Sync"
                                     message:sync.serverURL
                                     actions:actions
                                  sourceView:self.view
                                  sourceRect:[self.chrome moreButtonRectInHostView]
                                       theme:theme];
}

@end
