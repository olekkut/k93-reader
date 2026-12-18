#import "K93PDFReaderViewController.h"
#import "K93PDFDocument.h"
#import "K93PDFCropMath.h"
#import "K93TiledPDFView.h"
#import "K93ArticleFlow.h"
#import "K93ScanEnhancer.h"
#import "K93CropOverlayView.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93ReaderChrome.h"
#import "K93SettingsPanel.h"
#import "K93CustomizeSheetViewController.h"
#import "K93LineGuideOverlayView.h"
#import "K93PageStageController.h"
#import "K93InkOverlayView.h"
#import "K93InkToolbarView.h"
#import "K93OverlayViewController.h"
#import "K93TOCBookmarksViewController.h"
#import "K93BookDetailsViewController.h"
#import "K93AudioPlayerViewController.h"
#import "K93KoSyncClient.h"
#import "K93ModuleRegistry.h"
#import "K93DictionaryViewController.h"
#import "K93MemoryCoordinator.h"
#import "K93ReaderTelemetry.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static const CGFloat kK93PeekZoneSize      = 52.0;
static const CGFloat kK93LinkPopoverWidth  = 360.0;
static const CGFloat kK93LinkPopoverHeight = 220.0;

static CGFloat k93_pdfReaderOnePx(void) {
    CGFloat s = [UIScreen mainScreen].scale;
    return (s > 1.0) ? (1.0 / s) : 1.0;
}

@interface K93PDFNavSnapshot : NSObject
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, assign) CGFloat zoomScale;
@property (nonatomic, assign) CGPoint contentOffset;
@property (nonatomic, assign) NSInteger articleFlowStep;
@end

@implementation K93PDFNavSnapshot
@end

#pragma mark - 3-Slot Recycled PDF Page Slot View

@interface K93PDFPageSlotView : UIView <UIScrollViewDelegate>
@property (nonatomic, strong) UIScrollView *zoomScrollView;
@property (nonatomic, strong) UIView *pageContainerView;
@property (nonatomic, strong) UIImageView *underlayImageView;
@property (nonatomic, strong, nullable) K93TiledPDFView *tiledView;

@property (nonatomic, assign) NSInteger boundPageIndex;
@property (nonatomic, assign) CGRect renderedFullPageRect;
@property (nonatomic, assign) CGRect renderedBaseCropRect;
@property (nonatomic, assign) CGSize renderedViewportSize;
@property (nonatomic, assign) CGSize renderedTargetFrameSize;
@property (nonatomic, assign) K93PDFCropMode renderedCropMode;
@property (nonatomic, assign) CGRect renderedOddNormCrop;
@property (nonatomic, assign) CGRect renderedEvenNormCrop;
@property (nonatomic, assign) K93ScanEnhanceConfig renderedEnhanceConfig;
@property (nonatomic, assign) BOOL continuousStageMode;
@property (nonatomic, assign) CGFloat continuousScale;

@property (nonatomic, copy, nullable) void (^onWillBeginZooming)(K93PDFPageSlotView *slot);
@property (nonatomic, copy, nullable) void (^onDidEndZooming)(K93PDFPageSlotView *slot, CGFloat scale);
@property (nonatomic, copy, nullable) void (^onDidZoomOrScroll)(K93PDFPageSlotView *slot);

- (void)applyContinuousStageMode:(BOOL)continuous scale:(CGFloat)scale;
@end

@implementation K93PDFPageSlotView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _boundPageIndex = -1;
        _continuousScale = 1.0;

        _zoomScrollView = [[UIScrollView alloc] initWithFrame:self.bounds];
        _zoomScrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _zoomScrollView.delegate = self;
        _zoomScrollView.minimumZoomScale = 1.0;
        _zoomScrollView.maximumZoomScale = 8.0;
        _zoomScrollView.bouncesZoom = YES;
        _zoomScrollView.decelerationRate = UIScrollViewDecelerationRateFast;
        _zoomScrollView.showsHorizontalScrollIndicator = NO;
        _zoomScrollView.showsVerticalScrollIndicator = NO;
        [self addSubview:_zoomScrollView];

        _pageContainerView = [[UIView alloc] initWithFrame:_zoomScrollView.bounds];
        _pageContainerView.userInteractionEnabled = NO;
        [_zoomScrollView addSubview:_pageContainerView];

        _underlayImageView = [[UIImageView alloc] initWithFrame:_pageContainerView.bounds];
        _underlayImageView.contentMode = UIViewContentModeScaleToFill;
        _underlayImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _underlayImageView.userInteractionEnabled = NO;
        [_pageContainerView addSubview:_underlayImageView];
    }
    return self;
}

- (void)dealloc {
    _zoomScrollView.delegate = nil;
    [self unbindAndDetach];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.continuousStageMode) {
        self.zoomScrollView.frame = self.bounds;
        self.zoomScrollView.contentSize = self.bounds.size;
        self.zoomScrollView.contentOffset = CGPointZero;
        self.pageContainerView.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    }
}

- (void)applyContinuousStageMode:(BOOL)continuous scale:(CGFloat)scale {
    CGFloat clampedScale = MAX(1.0, scale);
    self.continuousStageMode = continuous;
    self.continuousScale = continuous ? clampedScale : 1.0;

    if (continuous) {
        self.zoomScrollView.scrollEnabled = NO;
        self.zoomScrollView.pinchGestureRecognizer.enabled = NO;
        if (fabs(self.zoomScrollView.zoomScale - 1.0) > 0.001) {
            self.zoomScrollView.zoomScale = 1.0;
        }
        self.zoomScrollView.frame = self.bounds;
        self.zoomScrollView.contentSize = self.bounds.size;
        self.zoomScrollView.contentOffset = CGPointZero;
        if (self.renderedTargetFrameSize.width > 1.0 && self.renderedTargetFrameSize.height > 1.0) {
            if (!CGSizeEqualToSize(self.pageContainerView.bounds.size, self.renderedTargetFrameSize)) {
                self.pageContainerView.transform = CGAffineTransformIdentity;
                self.pageContainerView.bounds = CGRectMake(0.0, 0.0,
                                                           self.renderedTargetFrameSize.width,
                                                           self.renderedTargetFrameSize.height);
            }
            self.pageContainerView.transform = CGAffineTransformMakeScale(clampedScale, clampedScale);
            self.pageContainerView.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
        }
    } else {
        self.zoomScrollView.scrollEnabled = YES;
        self.zoomScrollView.pinchGestureRecognizer.enabled = YES;
        if (fabs(self.zoomScrollView.zoomScale - 1.0) < 0.001) {
            self.pageContainerView.transform = CGAffineTransformIdentity;
            if (self.renderedTargetFrameSize.width > 1.0 && self.renderedTargetFrameSize.height > 1.0) {
                self.pageContainerView.frame = CGRectMake(0.0, 0.0,
                                                          self.renderedTargetFrameSize.width,
                                                          self.renderedTargetFrameSize.height);
                self.zoomScrollView.contentSize = self.renderedTargetFrameSize;
                [self centerPageContainerView];
            }
        }
    }
}

- (void)centerPageContainerView {
    if (self.continuousStageMode) {
        self.pageContainerView.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
        return;
    }
    CGSize boundsSize = self.zoomScrollView.bounds.size;
    CGRect frameToCenter = self.pageContainerView.frame;
    frameToCenter.origin.x = (frameToCenter.size.width < boundsSize.width)
        ? (boundsSize.width - frameToCenter.size.width) * 0.5 : 0.0;
    frameToCenter.origin.y = (frameToCenter.size.height < boundsSize.height)
        ? (boundsSize.height - frameToCenter.size.height) * 0.5 : 0.0;
    self.pageContainerView.frame = frameToCenter;
}

- (void)unbindAndDetach {
    if (self.tiledView) {
        /* Detach tiled layer delegate and remove from superlayer immediately (never nil contents). */
        [self.tiledView invalidate];
        [self.tiledView removeFromSuperview];
        self.tiledView = nil;
    }
    self.underlayImageView.image = nil;
    self.pageContainerView.transform = CGAffineTransformIdentity;
    if (self.zoomScrollView.zoomScale != 1.0) {
        self.zoomScrollView.zoomScale = 1.0;
    }
    self.zoomScrollView.contentOffset = CGPointZero;
    self.boundPageIndex = -1;
    self.renderedBaseCropRect = CGRectZero;
    self.renderedFullPageRect = CGRectZero;
    self.renderedTargetFrameSize = CGSizeZero;
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    (void)scrollView;
    return self.continuousStageMode ? nil : self.pageContainerView;
}

- (void)scrollViewWillBeginZooming:(UIScrollView *)scrollView withView:(UIView *)view {
    (void)scrollView;
    (void)view;
    if (self.onWillBeginZooming) {
        self.onWillBeginZooming(self);
    }
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    (void)scrollView;
    [self centerPageContainerView];
    if (self.onDidZoomOrScroll) {
        self.onDidZoomOrScroll(self);
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    (void)scrollView;
    if (!self.continuousStageMode && self.onDidZoomOrScroll) {
        self.onDidZoomOrScroll(self);
    }
}

- (void)scrollViewDidEndZooming:(UIScrollView *)scrollView withView:(UIView *)view atScale:(CGFloat)scale {
    (void)scrollView;
    (void)view;
    [self centerPageContainerView];
    if (self.onDidZoomOrScroll) {
        self.onDidZoomOrScroll(self);
    }
    if (self.onDidEndZooming) {
        self.onDidEndZooming(self, scale);
    }
}

@end

#pragma mark - K93PDFReaderViewController

@interface K93PDFReaderViewController () <UIGestureRecognizerDelegate,
                                          K93ReaderChromeDelegate,
                                          K93PageStageDataSource,
                                          K93PageStageDelegate,
                                          K93InkOverlayViewDelegate,
                                          K93InkToolbarViewDelegate>
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, strong, nullable) K93PDFDocument *pdfDoc;
@property (nonatomic, strong) K93PageStageController *pageStage;
@property (nonatomic, strong) K93InkOverlayView *inkOverlayView;
@property (nonatomic, strong) K93InkToolbarView *inkToolbarView;
@property (nonatomic, strong) K93InkDrawGestureRecognizer *inkDrawRecognizer;
@property (nonatomic, assign) BOOL inkModeActive;
@property (nonatomic, strong) K93LineGuideOverlayView *lineGuideOverlay;
@property (nonatomic, strong) UITapGestureRecognizer *doubleTapRecognizer;
@property (nonatomic, strong) UITapGestureRecognizer *linkTapRecognizer;
@property (nonatomic, strong) K93ReaderChrome *chrome;
@property (nonatomic, weak, nullable) K93SettingsPanel *activeSettingsPanel;

/* Top-left 52x52pt full-page peek toggle */
@property (nonatomic, strong) UIButton *peekButton;
@property (nonatomic, strong) UILabel *peekBadgeLabel;
@property (nonatomic, assign) BOOL isFullPagePeeking;
@property (nonatomic, assign) CGFloat peekSavedZoomScale;
@property (nonatomic, assign) CGPoint peekSavedContentOffset;

/* Manual crop overlay & footnote/link quick-peek popover */
@property (nonatomic, strong, nullable) K93CropOverlayView *cropOverlayView;
@property (nonatomic, strong, nullable) UIView *linkPopoverBackdrop;
@property (nonatomic, strong, nullable) UIView *linkPopoverCard;
@property (nonatomic, strong, nullable) K93PDFLink *pendingPopoverLink;
@property (nonatomic, strong) NSMutableArray<K93PDFNavSnapshot *> *navBackStack;

/* Page, Article Flow & layout tracking */
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, assign) NSInteger articleFlowStep; /* 0..plan.count-1, or -1 for last step */
@property (nonatomic, assign) K93ArticleFlowPlan currentFlowPlan;
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, assign) BOOL forceResetZoomOnNextBind;
@property (nonatomic, assign) BOOL preserveArticleFlowStepOnNextStageChange;
@end

@implementation K93PDFReaderViewController

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _book = [book copy];
        _currentPage = MAX(0, book.currentPage);
        _articleFlowStep = 0;
        _navBackStack = [NSMutableArray array];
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
    /* Migrate legacy twoPageSpread flag cleanly into Article Flow if unset */
    if (self.settings.articleFlow == K93ArticleFlowModeOff && self.settings.twoPageSpread) {
        self.settings.articleFlow = K93ArticleFlowModeTwoColumn;
    }

    double openT0 = CACurrentMediaTime();
    self.pdfDoc = [[K93PDFDocument alloc] initWithFilePath:self.book.filePath];
    double openMs = (CACurrentMediaTime() - openT0) * 1000.0;
    if (self.pdfDoc && self.pdfDoc.pageCount > 0) {
        if (self.currentPage >= self.pdfDoc.pageCount) {
            self.currentPage = self.pdfDoc.pageCount - 1;
        }
        [K93ReaderTelemetry recordBookOpenFormat:@"PDF"
                                           title:self.book.title
                                   fileSizeBytes:self.book.fileSize
                                       pageCount:self.pdfDoc.pageCount
                                      durationMs:openMs
                                        cacheHit:NO
                                           error:nil];
    } else {
        self.currentPage = 0;
        NSError *openErr = [NSError errorWithDomain:@"org.olekkut.k93reader.pdf"
                                               code:-1
                                           userInfo:@{NSLocalizedDescriptionKey: @"Unable to open PDF document."}];
        [K93ReaderTelemetry recordBookOpenFormat:@"PDF"
                                           title:self.book.title
                                   fileSizeBytes:self.book.fileSize
                                       pageCount:0
                                      durationMs:openMs
                                        cacheHit:NO
                                           error:openErr];
    }

    self.pageStage = [[K93PageStageController alloc] initWithFrame:self.view.bounds];
    self.pageStage.dataSource = self;
    self.pageStage.delegate = self;
    self.pageStage.turnMode = [K93PageStageController savedPageTurnMode];
    self.pageStage.rightToLeft = (self.settings.readingDirection == K93ReadingDirectionRTL);
    self.pageStage.verticalPageGap = 12.0;
    self.pageStage.continuousZoomEnabled = YES;
    [self.view addSubview:self.pageStage.stageView];

    /* Viewport-bounded style-bucketed Vector Ink overlay (inside stageView above scrollView,
     * strictly below 20px topStatusBarGuardView and 1x zoomResetBadgeButton). */
    self.inkOverlayView = [[K93InkOverlayView alloc] initWithFrame:self.pageStage.stageView.bounds];
    self.inkOverlayView.bookId = self.book.bookId;
    self.inkOverlayView.delegate = self;
    [self.pageStage.stageView insertSubview:self.inkOverlayView aboveSubview:self.pageStage.scrollView];

    self.doubleTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    self.doubleTapRecognizer.numberOfTapsRequired = 2;
    self.doubleTapRecognizer.delegate = self;
    [self.pageStage.stageView addGestureRecognizer:self.doubleTapRecognizer];

    self.linkTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleLinkTap:)];
    self.linkTapRecognizer.numberOfTapsRequired = 1;
    self.linkTapRecognizer.delegate = self;
    [self.linkTapRecognizer requireGestureRecognizerToFail:self.doubleTapRecognizer];
    [self.pageStage.stageView addGestureRecognizer:self.linkTapRecognizer];

    self.inkDrawRecognizer = [[K93InkDrawGestureRecognizer alloc] initWithTarget:self.inkOverlayView
                                                                          action:@selector(handleDrawGesture:)];
    self.inkDrawRecognizer.delegate = self;
    self.inkDrawRecognizer.enabled = NO;
    [self.pageStage.stageView addGestureRecognizer:self.inkDrawRecognizer];

    self.lineGuideOverlay = [[K93LineGuideOverlayView alloc] initWithFrame:self.view.bounds];
    [self.lineGuideOverlay setLineHeight:27.0 stepHeight:28.0];
    self.lineGuideOverlay.level = [K93LineGuideOverlayView savedLineGuideLevel];
    [self.view addSubview:self.lineGuideOverlay];

    self.chrome = [[K93ReaderChrome alloc] init];
    self.chrome.delegate = self;
    self.chrome.presenterViewController = self;
    self.chrome.footerVisible = self.settings.showFooter;
    self.chrome.showProgressBar = YES;
    self.chrome.showHighlightButton = NO;
    self.chrome.showSearchButton = NO;
    self.chrome.showInkButton = YES;
    self.chrome.showDocumentTools = YES;
    self.chrome.horizontalSwipesEnabled = (self.pageStage.turnMode == K93PageTurnModeInstant);
    self.chrome.lineGuideLevel = self.lineGuideOverlay.level;
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    self.chrome.showDictionaryButton = [reg isModuleEnabled:K93ModuleIdDictionary];
    self.chrome.showSyncButton = [reg isModuleEnabled:K93ModuleIdKoSync];
    self.chrome.showAudioButton = ([self pairedAudiobookForCurrentBook] != nil);
    [self.chrome attachToView:self.view];
    [self.chrome setBookTitle:(self.book.title.length > 0 ? self.book.title : self.book.fileName)];

    if (self.chrome.tapRecognizer) {
        [self.chrome.tapRecognizer requireGestureRecognizerToFail:self.doubleTapRecognizer];
        [self.chrome.tapRecognizer requireGestureRecognizerToFail:self.linkTapRecognizer];
    }

    /* Floating 422x48 px Specular Glass Vector Ink Toolbar */
    K93Theme *initTheme = [K93Theme themeForMode:self.settings.themeMode];
    self.inkToolbarView = [[K93InkToolbarView alloc] initWithTheme:initTheme];
    self.inkToolbarView.delegate = self;
    self.inkToolbarView.hidden = YES;
    self.inkToolbarView.alpha = 0.0;
    self.inkDrawRecognizer.excludedView = self.inkToolbarView;
    self.inkOverlayView.activeTool = self.inkToolbarView.selectedTool;
    self.inkOverlayView.activeColorARGB = self.inkToolbarView.selectedColorARGB;
    self.inkOverlayView.activeWidthNorm = self.inkToolbarView.selectedWidthNorm;
    [self.view addSubview:self.inkToolbarView];

    /* 52x52pt Top-Left Full-Page Peek zone (zero blur, zero drop shadow) */
    self.peekButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.peekButton.frame = CGRectMake(0.0, 0.0, kK93PeekZoneSize, kK93PeekZoneSize);
    self.peekButton.backgroundColor = [UIColor clearColor];
    self.peekButton.accessibilityLabel = @"Full Page Peek";
    [self.peekButton addTarget:self action:@selector(handlePeekButtonTapped) forControlEvents:UIControlEventTouchUpInside];

    self.peekBadgeLabel = [[UILabel alloc] initWithFrame:CGRectMake(8.0, 12.0, 36.0, 22.0)];
    self.peekBadgeLabel.font = [UIFont boldSystemFontOfSize:10.5];
    self.peekBadgeLabel.textAlignment = NSTextAlignmentCenter;
    self.peekBadgeLabel.layer.cornerRadius = 4.0;
    self.peekBadgeLabel.layer.borderWidth = k93_pdfReaderOnePx();
    self.peekBadgeLabel.userInteractionEnabled = NO;
    [self.peekButton addSubview:self.peekBadgeLabel];
    [self.view addSubview:self.peekButton];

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
    [self updatePeekButtonAppearance];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    self.chrome.showAudioButton = ([self pairedAudiobookForCurrentBook] != nil);
    [self.inkOverlayView reloadVisiblePagesFromDatabase];
    [self syncInkOverlayGeometry];

    K93PDFPageSlotView *active = [self activeSlotView];
    BOOL atRestZoom = (self.pageStage.turnMode == K93PageTurnModeScroll)
        ? (self.pageStage.continuousZoomScale <= 1.05)
        : (active && active.zoomScrollView.zoomScale <= 1.05);
    if (self.pdfDoc && active && active.boundPageIndex == self.currentPage &&
        atRestZoom &&
        self.lastViewportSize.width >= 10.0 && self.lastViewportSize.height >= 10.0) {
        [self.pdfDoc preheatNeighborsForPage:self.currentPage
                                viewportSize:self.lastViewportSize
                                    cropMode:[self effectiveCropModeForCurrentStageMode]
                                 oddNormCrop:self.settings.oddCropRect
                                evenNormCrop:self.settings.evenCropRect
                               enhanceConfig:K93ScanEnhanceConfigFromSettings(self.settings)];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.inkOverlayView cancelActiveStroke];
    [self persistProgress];
    [self.pdfDoc cancelPendingPreheat];
    [self.pdfDoc clearCache];
    [K93ScanEnhancer releaseScratchBuffers];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) {
        [self.pageStage evictAllSlots];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.pageStage evictAllSlots];
    [self.chrome detach];
    [self.pdfDoc cancelPendingPreheat];
    [self.pdfDoc clearCache];
    [K93ScanEnhancer releaseScratchBuffers];
}

- (BOOL)prefersStatusBarHidden {
    return !self.chrome.isHUDVisible;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return [K93Theme themeForMode:self.settings.themeMode].statusBarStyle;
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [self.pdfDoc cancelPendingPreheat];
    [self.pdfDoc clearCache];
    [K93ScanEnhancer releaseScratchBuffers];
    [self.pageStage evictNonCurrentSlotsForMemoryWarning];
    [self syncInkOverlayGeometry];
    [self.inkOverlayView handleMemoryWarning];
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
    [self.pdfDoc cancelPendingPreheat];
    [self.pdfDoc clearCache];
    [K93ScanEnhancer releaseScratchBuffers];
    [self.pageStage evictNonCurrentSlotsForMemoryWarning];
    [self syncInkOverlayGeometry];
    [self.inkOverlayView handleMemoryWarning];
}

- (void)handleResetTiledZoomNotification:(NSNotification *)note {
    (void)note;
    [self.pdfDoc cancelPendingPreheat];
    [self.pdfDoc clearCache];
    [K93ScanEnhancer releaseScratchBuffers];
    /* Safely reset zoom scale without ever mutating tiled layer contents */
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.isFullPagePeeking = NO;
        if (s.pageStage.turnMode == K93PageTurnModeScroll) {
            [s.pageStage resetContinuousZoomAnimated:NO];
        } else {
            K93PDFPageSlotView *active = [s activeSlotView];
            if (active && active.zoomScrollView.zoomScale > 1.01) {
                [active.zoomScrollView setZoomScale:1.0 animated:NO];
                [active centerPageContainerView];
            }
        }
        [s syncInteractiveScrollEnabled];
        [s updatePeekButtonAppearance];
        [s syncInkOverlayGeometry];
    });
}

- (K93PDFCropMode)effectiveCropModeForCurrentStageMode {
    if (self.pageStage.turnMode == K93PageTurnModeScroll &&
        self.settings.pdfCropMode == K93PDFCropModeFitWidth) {
        return K93PDFCropModeFitPage;
    }
    return self.settings.pdfCropMode;
}

- (void)applyPageTurnModeTransition:(K93PageTurnMode)mode {
    BOOL wasContinuous = (self.pageStage.turnMode == K93PageTurnModeScroll);
    BOOL isContinuous = (mode == K93PageTurnModeScroll);
    self.pageStage.turnMode = mode;
    self.chrome.horizontalSwipesEnabled = (mode == K93PageTurnModeInstant);
    if (wasContinuous != isContinuous && self.settings.pdfCropMode == K93PDFCropModeFitWidth) {
        [self.pdfDoc invalidatePreheatCache];
        self.forceResetZoomOnNextBind = YES;
        [self.pageStage rebindResidentPages];
        self.forceResetZoomOnNextBind = NO;
    } else {
        [self syncResidentSlotsForCurrentStageMode];
    }
    [self syncInteractiveScrollEnabled];
    [self updatePeekButtonAppearance];
    [self syncInkOverlayGeometry];
}

- (void)handlePageTurnModeChanged:(NSNotification *)note {
    (void)note;
    K93PageTurnMode mode = [K93PageStageController savedPageTurnMode];
    if (self.pageStage.turnMode != mode) {
        [self applyPageTurnModeTransition:mode];
    }
}

- (void)handleLineGuideLevelChanged:(NSNotification *)note {
    (void)note;
    K93LineGuideLevel lvl = [K93LineGuideOverlayView savedLineGuideLevel];
    self.lineGuideOverlay.level = lvl;
    self.chrome.lineGuideLevel = lvl;
}

#pragma mark - Helpers & Layout

- (nullable K93PDFPageSlotView *)activeSlotView {
    UIView *v = [self.pageStage currentPageView];
    return [v isKindOfClass:[K93PDFPageSlotView class]] ? (K93PDFPageSlotView *)v : nil;
}

- (void)syncResidentSlotsForCurrentStageMode {
    BOOL isContinuous = (self.pageStage.turnMode == K93PageTurnModeScroll);
    CGFloat z = isContinuous ? self.pageStage.continuousZoomScale : 1.0;
    NSUInteger panTouches = self.inkModeActive ? 2U : 1U;
    self.pageStage.scrollView.panGestureRecognizer.minimumNumberOfTouches = panTouches;
    for (UIView *v in [self.pageStage residentPageViews]) {
        if ([v isKindOfClass:[K93PDFPageSlotView class]]) {
            K93PDFPageSlotView *slot = (K93PDFPageSlotView *)v;
            [slot applyContinuousStageMode:isContinuous scale:z];
            slot.zoomScrollView.panGestureRecognizer.minimumNumberOfTouches = panTouches;
        }
    }
}

- (void)syncInteractiveScrollEnabled {
    BOOL isContinuous = (self.pageStage.turnMode == K93PageTurnModeScroll);
    K93PDFPageSlotView *active = [self activeSlotView];
    BOOL blocked;
    if (isContinuous) {
        /* Continuous Vertical Scroll decouples zoom from scrolling: user is NEVER trapped when zoomed! */
        blocked = (self.cropOverlayView != nil || self.linkPopoverBackdrop != nil);
    } else {
        blocked = (self.cropOverlayView != nil ||
                   self.linkPopoverBackdrop != nil ||
                   self.settings.zoomLock ||
                   (active != nil && active.zoomScrollView.zoomScale > 1.05));
    }
    self.pageStage.interactiveScrollEnabled = !blocked;
    self.pageStage.zoomResetBadgeSuppressed = (self.chrome.isHUDVisible ||
                                               self.cropOverlayView != nil ||
                                               self.linkPopoverBackdrop != nil);
    NSUInteger panTouches = self.inkModeActive ? 2U : 1U;
    self.pageStage.scrollView.panGestureRecognizer.minimumNumberOfTouches = panTouches;
    for (UIView *v in [self.pageStage residentPageViews]) {
        if ([v isKindOfClass:[K93PDFPageSlotView class]]) {
            ((K93PDFPageSlotView *)v).zoomScrollView.panGestureRecognizer.minimumNumberOfTouches = panTouches;
        }
    }
}

- (void)syncInkOverlayGeometry {
    if (!self.inkOverlayView || !self.pdfDoc) return;
    NSMutableArray<K93InkVisiblePage *> *pages = [NSMutableArray arrayWithCapacity:K93_PAGE_STAGE_MAX_SLOTS];
    BOOL isContinuous = (self.pageStage.turnMode == K93PageTurnModeScroll);
    for (UIView *v in [self.pageStage residentPageViews]) {
        if (![v isKindOfClass:[K93PDFPageSlotView class]]) continue;
        K93PDFPageSlotView *slot = (K93PDFPageSlotView *)v;
        if (slot.boundPageIndex < 0) continue;

        CGRect pageRect = [slot.pageContainerView convertRect:slot.pageContainerView.bounds toView:self.inkOverlayView];
        if (pageRect.size.width <= 1.0 || pageRect.size.height <= 1.0) continue;

        K93NormRect cropNorm = [self normalizedTopLeftRectForPDFCrop:slot.renderedBaseCropRect
                                                        fullPageRect:slot.renderedFullPageRect];
        CGFloat cw = MAX(1e-4, (CGFloat)cropNorm.w);
        CGFloat ch = MAX(1e-4, (CGFloat)cropNorm.h);
        CGFloat fullW = pageRect.size.width / cw;
        CGFloat fullH = pageRect.size.height / ch;
        CGFloat fullX = pageRect.origin.x - (CGFloat)cropNorm.x * fullW;
        CGFloat fullY = pageRect.origin.y - (CGFloat)cropNorm.y * fullH;

        K93InkVisiblePage *vp = [[K93InkVisiblePage alloc] init];
        vp.pageIndex = slot.boundPageIndex;
        vp.pageRectInOverlay = pageRect;
        vp.fullPageRectInOverlay = CGRectMake(fullX, fullY, fullW, fullH);
        vp.basePageWidth = MAX(100.0, slot.renderedTargetFrameSize.width / cw);
        vp.zoomScale = isContinuous ? self.pageStage.continuousZoomScale : slot.zoomScrollView.zoomScale;
        [pages addObject:vp];
    }
    [self.inkOverlayView updateVisiblePages:pages];
    [self syncInkToolbarState];
}

- (void)syncInkToolbarState {
    if (!self.inkToolbarView || !self.inkOverlayView) return;
    self.inkToolbarView.canUndo = self.inkOverlayView.canUndo;
    self.inkToolbarView.canRedo = self.inkOverlayView.canRedo;
    self.inkToolbarView.canClear = ([self.inkOverlayView strokeCountForPageIndex:self.currentPage] > 0);
}

- (void)setInkModeActive:(BOOL)active animated:(BOOL)animated {
    if (_inkModeActive == active) return;
    _inkModeActive = active;
    self.inkOverlayView.inkModeActive = active;
    self.inkDrawRecognizer.enabled = active;
    self.chrome.inkModeActive = active;

    if (active) {
        [self dismissLinkPopover];
        if ([self isSettingsCardPresented]) {
            [self.activeSettingsPanel dismissFloatingCardAnimated:NO];
            self.activeSettingsPanel = nil;
        }
        [self.chrome setHUDVisible:NO animated:animated];
        self.inkOverlayView.activeTool = self.inkToolbarView.selectedTool;
        self.inkOverlayView.activeColorARGB = self.inkToolbarView.selectedColorARGB;
        self.inkOverlayView.activeWidthNorm = self.inkToolbarView.selectedWidthNorm;
        self.inkToolbarView.hidden = NO;
        [self.view bringSubviewToFront:self.inkToolbarView];
        [self syncInkOverlayGeometry];
    } else {
        [self.inkOverlayView cancelActiveStroke];
        [self.inkToolbarView dismissPickerTray];
    }

    [self syncInteractiveScrollEnabled];
    [self updatePeekButtonAppearance];

    void (^changes)(void) = ^{
        self.inkToolbarView.alpha = active ? 1.0 : 0.0;
    };
    void (^done)(BOOL) = ^(BOOL finished) {
        (void)finished;
        if (!self.inkModeActive) {
            self.inkToolbarView.hidden = YES;
        }
    };
    if (animated) {
        [UIView animateWithDuration:0.18 animations:changes completion:done];
    } else {
        changes();
        done(YES);
    }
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

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat footerH = self.settings.showFooter ? 24.0 : 0.0;
    CGRect contentFrame = CGRectMake(0.0, 0.0, floor(CGRectGetWidth(bounds)), MAX(100.0, floor(CGRectGetHeight(bounds) - footerH)));

    [self.pageStage layoutInFrame:contentFrame];
    self.inkOverlayView.frame = self.pageStage.stageView.bounds;
    self.lineGuideOverlay.frame = contentFrame;
    [self.chrome layoutInBounds:bounds];

    CGFloat tbW = MIN(kK93InkToolbarWidth, floor(CGRectGetWidth(bounds) - 24.0));
    CGFloat tbH = kK93InkToolbarHeight;
    CGFloat tbX = floor((CGRectGetWidth(bounds) - tbW) * 0.5);
    CGFloat tbY = floor(CGRectGetHeight(contentFrame) - tbH - 20.0);
    self.inkToolbarView.frame = CGRectMake(tbX, MAX(28.0, tbY), tbW, tbH);

    self.peekButton.frame = CGRectMake(0.0, 0.0, kK93PeekZoneSize, kK93PeekZoneSize);
    if (self.cropOverlayView) {
        self.cropOverlayView.frame = bounds;
    }
    if (self.linkPopoverBackdrop) {
        self.linkPopoverBackdrop.frame = bounds;
        [self layoutLinkPopoverCardInBounds:bounds];
    }

    if (!CGSizeEqualToSize(self.lastViewportSize, contentFrame.size)) {
        self.lastViewportSize = contentFrame.size;
        self.forceResetZoomOnNextBind = YES;
        [self.pageStage reloadDataAndGoToPage:self.currentPage];
        self.forceResetZoomOnNextBind = NO;
        [self afterCurrentPageChangedAnimatedFlow:NO];
    } else {
        [self syncInkOverlayGeometry];
    }
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.backgroundColor;
    [self.pageStage applyTheme:theme];
    [self.lineGuideOverlay applyTheme:theme];
    [self.chrome applyTheme:theme];
    [self.inkToolbarView applyTheme:theme];
    [self.cropOverlayView applyTheme:theme];
    for (UIView *v in [self.pageStage residentPageViews]) {
        if ([v isKindOfClass:[K93PDFPageSlotView class]]) {
            K93PDFPageSlotView *slot = (K93PDFPageSlotView *)v;
            slot.backgroundColor = theme.backgroundColor;
            slot.zoomScrollView.backgroundColor = theme.backgroundColor;
            slot.pageContainerView.backgroundColor = theme.backgroundColor;
        }
    }
    [self updatePeekButtonAppearance];
    [self setNeedsStatusBarAppearanceUpdate];
}

#pragma mark - Normalized Crop & Article Flow Geometry

- (K93NormRect)normalizedTopLeftRectForPDFCrop:(CGRect)cropRect fullPageRect:(CGRect)fullRect {
    if (fullRect.size.width <= 1.0 || fullRect.size.height <= 1.0 || CGRectIsEmpty(cropRect)) {
        K93NormRect full = { 0.0, 0.0, 1.0, 1.0 };
        return full;
    }
    double nx = (double)(cropRect.origin.x / fullRect.size.width);
    double ny = 1.0 - (double)((cropRect.origin.y + cropRect.size.height) / fullRect.size.height);
    double nw = (double)(cropRect.size.width / fullRect.size.width);
    double nh = (double)(cropRect.size.height / fullRect.size.height);
    K93NormRect raw = { nx, ny, nw, nh };
    return k93_norm_rect_clamp(raw);
}

- (void)recomputeArticleFlowPlanForBaseCrop:(CGRect)baseCrop fullPage:(CGRect)fullPage viewport:(CGSize)viewport {
    K93NormRect baseNorm = [self normalizedTopLeftRectForPDFCrop:baseCrop fullPageRect:fullPage];
    K93ArticleFlowKind kind = K93ArticleFlowOff;
    if (self.settings.articleFlow == K93ArticleFlowModeTwoColumn) {
        kind = K93ArticleFlowTwoColumn;
    } else if (self.settings.articleFlow == K93ArticleFlowModeQuadrant) {
        kind = K93ArticleFlowQuadrant;
    }
    K93ArticleFlowDirection dir = (self.settings.readingDirection == K93ReadingDirectionRTL)
        ? K93ArticleFlowRTL : K93ArticleFlowLTR;
    double pageAspect = (fullPage.size.height > 1.0) ? ((double)fullPage.size.width / (double)fullPage.size.height) : 0.77;
    double viewAspect = (viewport.height > 1.0) ? ((double)viewport.width / (double)viewport.height) : 0.75;

    K93ArticleFlowPlan plan;
    k93_article_flow_compute(baseNorm, kind, dir, pageAspect, viewAspect, &plan);
    self.currentFlowPlan = plan;

    if (self.articleFlowStep < 0) {
        self.articleFlowStep = (plan.count > 0) ? (NSInteger)(plan.count - 1) : 0;
    } else if ((NSUInteger)self.articleFlowStep >= plan.count) {
        self.articleFlowStep = (plan.count > 0) ? (NSInteger)(plan.count - 1) : 0;
    }
}

- (void)applyArticleFlowStepAnimated:(BOOL)animated {
    if (self.settings.articleFlow == K93ArticleFlowModeOff || self.currentFlowPlan.count <= 1) {
        return;
    }
    if (self.articleFlowStep < 0 || (NSUInteger)self.articleFlowStep >= self.currentFlowPlan.count) {
        return;
    }
    K93PDFPageSlotView *slot = [self activeSlotView];
    if (!slot || slot.continuousStageMode) return;

    K93NormRect baseNorm = [self normalizedTopLeftRectForPDFCrop:slot.renderedBaseCropRect
                                                    fullPageRect:slot.renderedFullPageRect];
    if (baseNorm.w <= 1e-4 || baseNorm.h <= 1e-4) return;

    K93NormRect stepNorm = self.currentFlowPlan.rects[(size_t)self.articleFlowStep];
    CGSize pageSize = slot.pageContainerView.bounds.size;
    if (pageSize.width <= 1.0 || pageSize.height <= 1.0) return;

    double rx = (stepNorm.x - baseNorm.x) / baseNorm.w;
    double ry = (stepNorm.y - baseNorm.y) / baseNorm.h;
    double rw = stepNorm.w / baseNorm.w;
    double rh = stepNorm.h / baseNorm.h;

    if (rx < 0.0) rx = 0.0;
    if (ry < 0.0) ry = 0.0;
    if (rx + rw > 1.0) rw = 1.0 - rx;
    if (ry + rh > 1.0) rh = 1.0 - ry;

    CGRect zoomRect = CGRectMake((CGFloat)rx * pageSize.width,
                                 (CGFloat)ry * pageSize.height,
                                 MAX(16.0, (CGFloat)rw * pageSize.width),
                                 MAX(16.0, (CGFloat)rh * pageSize.height));

    self.isFullPagePeeking = NO;
    [slot.zoomScrollView zoomToRect:zoomRect animated:animated];
    [slot centerPageContainerView];
    [self syncInteractiveScrollEnabled];
    [self updateChapterChromeTitle];
    [self updatePeekButtonAppearance];
}

- (void)updateChapterChromeTitle {
    NSString *chapterTitle = [self outlineTitleForPage:self.currentPage];
    if (self.settings.articleFlow != K93ArticleFlowModeOff && self.currentFlowPlan.count > 1) {
        NSString *tag = [NSString stringWithFormat:@"Flow %ld/%lu",
                         (long)(self.articleFlowStep + 1),
                         (unsigned long)self.currentFlowPlan.count];
        chapterTitle = (chapterTitle.length > 0)
            ? [NSString stringWithFormat:@"%@ | %@", chapterTitle, tag]
            : tag;
    }
    [self.chrome updatePageIndex:self.currentPage
                      totalPages:self.pdfDoc.pageCount
                    chapterTitle:chapterTitle];
}

#pragma mark - 3-Slot PDF Page Binding

- (void)bindPDFSlot:(K93PDFPageSlotView *)slot toPageIndex:(NSInteger)pageIndex resetZoom:(BOOL)resetZoom {
    if (!slot || !self.pdfDoc || pageIndex < 0 || pageIndex >= self.pdfDoc.pageCount) return;

    /* Always compute 1x page target size from unzoomed stage viewport (not scaled continuous slot bounds). */
    CGSize viewport = self.pageStage.stageView.bounds.size;
    if (viewport.width < 10.0 || viewport.height < 10.0) {
        viewport = self.lastViewportSize;
    }
    if (viewport.width < 10.0 || viewport.height < 10.0) {
        viewport = slot.bounds.size;
    }
    if (viewport.width < 10.0 || viewport.height < 10.0) return;

    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    slot.backgroundColor = theme.backgroundColor;
    slot.zoomScrollView.backgroundColor = theme.backgroundColor;
    slot.pageContainerView.backgroundColor = theme.backgroundColor;

    K93ScanEnhanceConfig enhanceCfg = K93ScanEnhanceConfigFromSettings(self.settings);
    K93PDFCropMode effectiveCropMode = [self effectiveCropModeForCurrentStageMode];
    CGRect activeOddNorm = self.settings.oddCropRect;
    CGRect activeEvenNorm = self.settings.evenCropRect;

    /* 1. Try instant zero-stall hit from background neighbor pre-heat cache */
    CGRect baseCrop = CGRectZero;
    UIImage *underlay = [self.pdfDoc preheatedUnderlayForPage:pageIndex
                                                 viewportSize:viewport
                                                     cropMode:effectiveCropMode
                                                  oddNormCrop:activeOddNorm
                                                 evenNormCrop:activeEvenNorm
                                                enhanceConfig:enhanceCfg
                                                  outCropRect:&baseCrop];

    CGRect fullPageRect = [self.pdfDoc mediaBoxForPage:pageIndex];
    if (CGRectIsEmpty(baseCrop)) {
        baseCrop = [self.pdfDoc cropRectForPage:pageIndex
                                           mode:effectiveCropMode
                                    oddNormCrop:activeOddNorm
                                   evenNormCrop:activeEvenNorm];
        if (CGRectIsEmpty(baseCrop)) {
            baseCrop = fullPageRect;
        }
    }

    CGSize targetFrameSize = [K93PDFDocument targetSizeForCropRect:baseCrop
                                                        inViewport:viewport
                                                          cropMode:effectiveCropMode];
    if (targetFrameSize.width < 1.0 || targetFrameSize.height < 1.0) return;

    if (underlay == nil) {
        underlay = [self.pdfDoc renderUnderlayForPage:pageIndex
                                             cropRect:baseCrop
                                           targetSize:targetFrameSize
                                        enhanceConfig:enhanceCfg];
    }

    BOOL geometryUnchanged = (!resetZoom &&
                              slot.tiledView != nil &&
                              slot.boundPageIndex == pageIndex &&
                              CGRectEqualToRect(slot.renderedBaseCropRect, baseCrop) &&
                              fabs(slot.renderedTargetFrameSize.width - targetFrameSize.width) < 0.5 &&
                              fabs(slot.renderedTargetFrameSize.height - targetFrameSize.height) < 0.5);

    if (geometryUnchanged) {
        slot.underlayImageView.image = underlay;
        [slot.tiledView configureWithDocument:self.pdfDoc
                                    pageIndex:pageIndex
                                     cropRect:baseCrop
                                enhanceConfig:enhanceCfg];
    } else {
        if (slot.tiledView) {
            [slot.tiledView invalidate];
            [slot.tiledView removeFromSuperview];
            slot.tiledView = nil;
        }

        if (slot.zoomScrollView.zoomScale != 1.0) {
            slot.zoomScrollView.zoomScale = 1.0;
        }
        slot.pageContainerView.transform = CGAffineTransformIdentity;

        slot.pageContainerView.frame = CGRectMake(0.0, 0.0, targetFrameSize.width, targetFrameSize.height);
        slot.underlayImageView.frame = slot.pageContainerView.bounds;
        slot.underlayImageView.image = underlay;

        K93TiledPDFView *tiled = [[K93TiledPDFView alloc] initWithFrame:slot.pageContainerView.bounds
                                                               document:self.pdfDoc
                                                              pageIndex:pageIndex
                                                               cropRect:baseCrop
                                                          enhanceConfig:enhanceCfg];
        tiled.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [slot.pageContainerView addSubview:tiled];
        slot.tiledView = tiled;

        slot.zoomScrollView.contentSize = targetFrameSize;
        [slot centerPageContainerView];
        slot.zoomScrollView.contentOffset = CGPointZero;
    }

    slot.boundPageIndex = pageIndex;
    slot.renderedFullPageRect = fullPageRect;
    slot.renderedBaseCropRect = baseCrop;
    slot.renderedViewportSize = viewport;
    slot.renderedTargetFrameSize = targetFrameSize;
    slot.renderedCropMode = self.settings.pdfCropMode;
    slot.renderedOddNormCrop = activeOddNorm;
    slot.renderedEvenNormCrop = activeEvenNorm;
    slot.renderedEnhanceConfig = enhanceCfg;

    BOOL isContinuous = (self.pageStage.turnMode == K93PageTurnModeScroll);
    [slot applyContinuousStageMode:isContinuous scale:(isContinuous ? self.pageStage.continuousZoomScale : 1.0)];
    slot.zoomScrollView.panGestureRecognizer.minimumNumberOfTouches = self.inkModeActive ? 2U : 1U;
}

- (void)afterCurrentPageChangedAnimatedFlow:(BOOL)animatedFlow {
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0) return;

    K93PDFPageSlotView *active = [self activeSlotView];
    CGSize viewport = self.lastViewportSize;
    if (viewport.width < 10.0 || viewport.height < 10.0) {
        viewport = self.pageStage.stageView.bounds.size;
    }

    if (active) {
        [self recomputeArticleFlowPlanForBaseCrop:active.renderedBaseCropRect
                                         fullPage:active.renderedFullPageRect
                                         viewport:viewport];
        if (self.settings.articleFlow != K93ArticleFlowModeOff && self.currentFlowPlan.count > 1) {
            [self applyArticleFlowStepAnimated:animatedFlow];
        }
    }

    [self syncInteractiveScrollEnabled];
    [self updateChapterChromeTitle];
    [self updateBookmarkIndicator];
    [self updatePeekButtonAppearance];
    [self syncInkOverlayGeometry];
    [self persistProgress];

    BOOL atRestZoom = (self.pageStage.turnMode == K93PageTurnModeScroll)
        ? (self.pageStage.continuousZoomScale <= 1.05)
        : (!active || active.zoomScrollView.zoomScale <= 1.05);
    if (atRestZoom) {
        [self.pdfDoc preheatNeighborsForPage:self.currentPage
                                viewportSize:viewport
                                    cropMode:[self effectiveCropModeForCurrentStageMode]
                                 oddNormCrop:self.settings.oddCropRect
                                evenNormCrop:self.settings.evenCropRect
                               enhanceConfig:K93ScanEnhanceConfigFromSettings(self.settings)];
    } else {
        [self.pdfDoc cancelPendingPreheat];
    }
}

#pragma mark - K93PageStageDataSource & Delegate

- (NSInteger)numberOfPagesInPageStage:(K93PageStageController *)stage {
    (void)stage;
    return self.pdfDoc ? self.pdfDoc.pageCount : 0;
}

- (UIView *)pageStage:(K93PageStageController *)stage createPageViewForSlot:(NSInteger)slotIndex {
    (void)slotIndex;
    K93PDFPageSlotView *slot = [[K93PDFPageSlotView alloc] initWithFrame:stage.stageView.bounds];
    __weak typeof(self) weakSelf = self;
    slot.onWillBeginZooming = ^(K93PDFPageSlotView *s) {
        (void)s;
        weakSelf.isFullPagePeeking = NO;
        [weakSelf.pdfDoc cancelPendingPreheat];
    };
    slot.onDidEndZooming = ^(K93PDFPageSlotView *s, CGFloat scale) {
        (void)s;
        [weakSelf syncInteractiveScrollEnabled];
        [weakSelf updatePeekButtonAppearance];
        [weakSelf syncInkOverlayGeometry];
        if (scale <= 1.05 &&
            weakSelf.lastViewportSize.width >= 10.0 && weakSelf.lastViewportSize.height >= 10.0) {
            [weakSelf.pdfDoc preheatNeighborsForPage:weakSelf.currentPage
                                        viewportSize:weakSelf.lastViewportSize
                                            cropMode:[weakSelf effectiveCropModeForCurrentStageMode]
                                         oddNormCrop:weakSelf.settings.oddCropRect
                                        evenNormCrop:weakSelf.settings.evenCropRect
                                       enhanceConfig:K93ScanEnhanceConfigFromSettings(weakSelf.settings)];
        }
    };
    slot.onDidZoomOrScroll = ^(K93PDFPageSlotView *s) {
        (void)s;
        [weakSelf syncInkOverlayGeometry];
    };
    return slot;
}

- (void)pageStage:(K93PageStageController *)stage bindPageView:(UIView *)pageView toPageIndex:(NSInteger)pageIndex {
    (void)stage;
    if (![pageView isKindOfClass:[K93PDFPageSlotView class]]) return;
    [self bindPDFSlot:(K93PDFPageSlotView *)pageView
          toPageIndex:pageIndex
            resetZoom:self.forceResetZoomOnNextBind];
}

- (void)pageStage:(K93PageStageController *)stage unbindPageView:(UIView *)pageView fromPageIndex:(NSInteger)pageIndex {
    (void)stage;
    (void)pageIndex;
    if (![pageView isKindOfClass:[K93PDFPageSlotView class]]) return;
    [(K93PDFPageSlotView *)pageView unbindAndDetach];
}

- (void)pageStage:(K93PageStageController *)stage didChangeCurrentPageIndex:(NSInteger)pageIndex {
    (void)stage;
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(pageIndex, self.pdfDoc.pageCount - 1));
    [self dismissLinkPopover];
    self.isFullPagePeeking = NO;
    self.currentPage = clamped;
    if (self.preserveArticleFlowStepOnNextStageChange) {
        self.preserveArticleFlowStepOnNextStageChange = NO;
    } else {
        self.articleFlowStep = 0;
    }
    [self afterCurrentPageChangedAnimatedFlow:NO];
}

- (void)pageStageDidScroll:(K93PageStageController *)stage {
    (void)stage;
    [self syncInkOverlayGeometry];
}

- (void)pageStage:(K93PageStageController *)stage didChangeContinuousZoomScale:(CGFloat)zoomScale {
    (void)stage;
    [self.pdfDoc cancelPendingPreheat];
    for (UIView *v in [self.pageStage residentPageViews]) {
        if ([v isKindOfClass:[K93PDFPageSlotView class]]) {
            [(K93PDFPageSlotView *)v applyContinuousStageMode:YES scale:zoomScale];
        }
    }
    [self syncInkOverlayGeometry];
}

- (void)pageStage:(K93PageStageController *)stage didEndContinuousZoomAtScale:(CGFloat)zoomScale {
    (void)stage;
    [self syncInteractiveScrollEnabled];
    [self syncInkOverlayGeometry];
    if (zoomScale <= 1.05 &&
        self.lastViewportSize.width >= 10.0 && self.lastViewportSize.height >= 10.0) {
        [self.pdfDoc preheatNeighborsForPage:self.currentPage
                                viewportSize:self.lastViewportSize
                                    cropMode:[self effectiveCropModeForCurrentStageMode]
                                 oddNormCrop:self.settings.oddCropRect
                                evenNormCrop:self.settings.evenCropRect
                               enhanceConfig:K93ScanEnhanceConfigFromSettings(self.settings)];
    }
}

#pragma mark - K93InkOverlayViewDelegate & K93InkToolbarViewDelegate

- (void)inkOverlayViewDidChangeStrokes:(K93InkOverlayView *)overlay {
    (void)overlay;
    [self syncInkToolbarState];
}

- (void)inkOverlayViewDidBeginActiveStroke:(K93InkOverlayView *)overlay {
    (void)overlay;
    [self.inkToolbarView dismissPickerTray];
}

- (void)inkToolbar:(K93InkToolbarView *)toolbar didSelectTool:(K93InkToolType)tool {
    (void)toolbar;
    self.inkOverlayView.activeTool = tool;
    self.inkOverlayView.activeWidthNorm = self.inkToolbarView.selectedWidthNorm;
}

- (void)inkToolbar:(K93InkToolbarView *)toolbar didSelectColorARGB:(uint32_t)colorARGB {
    (void)toolbar;
    self.inkOverlayView.activeColorARGB = colorARGB;
}

- (void)inkToolbar:(K93InkToolbarView *)toolbar didSelectWidthNorm:(CGFloat)widthNorm widthIndex:(NSInteger)widthIndex {
    (void)toolbar;
    (void)widthIndex;
    self.inkOverlayView.activeWidthNorm = widthNorm;
}

- (void)inkToolbarDidTapUndo:(K93InkToolbarView *)toolbar {
    (void)toolbar;
    [self.inkOverlayView performUndo];
    [self syncInkToolbarState];
}

- (void)inkToolbarDidTapRedo:(K93InkToolbarView *)toolbar {
    (void)toolbar;
    [self.inkOverlayView performRedo];
    [self syncInkToolbarState];
}

- (void)inkToolbarDidTapClear:(K93InkToolbarView *)toolbar {
    (void)toolbar;
    if ([self.inkOverlayView clearStrokesOnPageIndex:self.currentPage]) {
        [self.chrome showToastMessage:@"Page ink cleared"];
    }
    [self syncInkToolbarState];
}

- (void)inkToolbarDidTapDone:(K93InkToolbarView *)toolbar {
    (void)toolbar;
    [self setInkModeActive:NO animated:YES];
}

#pragma mark - Navigation, Outline, Bookmarks & Persistence

- (NSString *)outlineTitleForPage:(NSInteger)pageIndex {
    NSString *best = @"";
    for (K93TOCItem *item in self.pdfDoc.tableOfContents) {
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
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0) return;
    double progress = (double)(self.currentPage + 1) / (double)self.pdfDoc.pageCount;
    [[K93Database sharedDatabase] updateProgressForBookId:self.book.bookId
                                              currentPage:self.currentPage
                                               totalPages:self.pdfDoc.pageCount
                                           currentChapter:0
                                               charOffset:0
                                                 progress:progress];
}

- (void)pushCurrentLocationToBackStack {
    K93PDFPageSlotView *active = [self activeSlotView];
    K93PDFNavSnapshot *snap = [[K93PDFNavSnapshot alloc] init];
    snap.pageIndex = self.currentPage;
    snap.zoomScale = active ? active.zoomScrollView.zoomScale : 1.0;
    snap.contentOffset = active ? active.zoomScrollView.contentOffset : CGPointZero;
    snap.articleFlowStep = self.articleFlowStep;
    [self.navBackStack addObject:snap];
    if (self.navBackStack.count > 16) {
        [self.navBackStack removeObjectAtIndex:0];
    }
    [self refreshJumpBackPill];
}

- (void)refreshJumpBackPill {
    K93PDFNavSnapshot *top = self.navBackStack.lastObject;
    if (!top) {
        [self.chrome hideJumpBackPillAnimated:YES];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self.chrome showJumpBackPillForPageIndex:top.pageIndex
                                  customTitle:nil
                                actionHandler:^{
        [weakSelf popNavigationBackStack];
    }];
}

- (void)popNavigationBackStack {
    K93PDFNavSnapshot *snap = self.navBackStack.lastObject;
    if (!snap) {
        [self.chrome hideJumpBackPillAnimated:YES];
        return;
    }
    [self.navBackStack removeLastObject];
    [self dismissLinkPopover];

    self.currentPage = MAX(0, MIN(snap.pageIndex, MAX(0, self.pdfDoc.pageCount - 1)));
    self.articleFlowStep = snap.articleFlowStep;
    self.forceResetZoomOnNextBind = YES;
    [self.pageStage goToPageIndex:self.currentPage animated:NO];
    self.forceResetZoomOnNextBind = NO;

    K93PDFPageSlotView *active = [self activeSlotView];
    if (active && snap.zoomScale > 1.05 && snap.zoomScale <= active.zoomScrollView.maximumZoomScale) {
        active.zoomScrollView.zoomScale = snap.zoomScale;
        [active centerPageContainerView];
        CGFloat maxX = MAX(0.0, active.zoomScrollView.contentSize.width - CGRectGetWidth(active.zoomScrollView.bounds));
        CGFloat maxY = MAX(0.0, active.zoomScrollView.contentSize.height - CGRectGetHeight(active.zoomScrollView.bounds));
        active.zoomScrollView.contentOffset = CGPointMake(MAX(0.0, MIN(maxX, snap.contentOffset.x)),
                                                          MAX(0.0, MIN(maxY, snap.contentOffset.y)));
    }
    [self afterCurrentPageChangedAnimatedFlow:NO];
    [self refreshJumpBackPill];
}

- (void)goToPage:(NSInteger)pageIndex recordBackStack:(BOOL)recordBack animated:(BOOL)animated {
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(pageIndex, self.pdfDoc.pageCount - 1));
    if (recordBack && clamped != self.currentPage) {
        [self pushCurrentLocationToBackStack];
    }
    [self dismissLinkPopover];
    [self.pdfDoc cancelPendingPreheat];
    self.isFullPagePeeking = NO;
    self.currentPage = clamped;
    self.articleFlowStep = 0;
    [self.pageStage goToPageIndex:clamped animated:animated];
    [self afterCurrentPageChangedAnimatedFlow:NO];
}

- (void)goToPage:(NSInteger)pageIndex {
    [self goToPage:pageIndex recordBackStack:NO animated:NO];
}

- (BOOL)isSettingsCardPresented {
    K93SettingsPanel *panel = self.activeSettingsPanel;
    return (panel != nil && panel.presentingViewController != nil);
}

#pragma mark - 52x52pt Top-Left Full-Page Peek

- (void)updatePeekButtonAppearance {
    BOOL isContinuous = (self.pageStage.turnMode == K93PageTurnModeScroll);
    K93PDFPageSlotView *active = [self activeSlotView];
    BOOL shouldShow = (!isContinuous &&
                       !self.inkModeActive &&
                       !self.chrome.isHUDVisible &&
                       self.cropOverlayView == nil &&
                       self.linkPopoverBackdrop == nil &&
                       ((active && active.zoomScrollView.zoomScale > 1.05) || self.isFullPagePeeking));
    self.peekButton.hidden = !shouldShow;
    self.pageStage.zoomResetBadgeSuppressed = (self.chrome.isHUDVisible ||
                                               self.cropOverlayView != nil ||
                                               self.linkPopoverBackdrop != nil);
    if (!shouldShow) return;

    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.peekBadgeLabel.backgroundColor = theme.elevatedSurface95Color;
    self.peekBadgeLabel.layer.borderColor = self.isFullPagePeeking ? theme.accentColor.CGColor : theme.hairlineColor.CGColor;
    self.peekBadgeLabel.textColor = self.isFullPagePeeking ? theme.accentColor : theme.inkColor;
    self.peekBadgeLabel.text = self.isFullPagePeeking ? @"Back" : @"1x";
    [self.view bringSubviewToFront:self.peekButton];
}

- (void)handlePeekButtonTapped {
    if (self.cropOverlayView != nil || [self isSettingsCardPresented]) return;
    [self dismissLinkPopover];
    K93PDFPageSlotView *active = [self activeSlotView];
    if (!active) return;

    if (self.isFullPagePeeking) {
        self.isFullPagePeeking = NO;
        CGFloat restoreZoom = MAX(1.0, MIN(self.peekSavedZoomScale, active.zoomScrollView.maximumZoomScale));
        CGPoint restoreOffset = self.peekSavedContentOffset;
        [UIView animateWithDuration:0.22 animations:^{
            active.zoomScrollView.zoomScale = restoreZoom;
            [active centerPageContainerView];
            CGFloat maxX = MAX(0.0, active.zoomScrollView.contentSize.width - CGRectGetWidth(active.zoomScrollView.bounds));
            CGFloat maxY = MAX(0.0, active.zoomScrollView.contentSize.height - CGRectGetHeight(active.zoomScrollView.bounds));
            active.zoomScrollView.contentOffset = CGPointMake(MAX(0.0, MIN(maxX, restoreOffset.x)),
                                                              MAX(0.0, MIN(maxY, restoreOffset.y)));
        } completion:^(BOOL finished) {
            (void)finished;
            [self syncInteractiveScrollEnabled];
            [self updatePeekButtonAppearance];
        }];
    } else if (active.zoomScrollView.zoomScale > 1.05) {
        self.peekSavedZoomScale = active.zoomScrollView.zoomScale;
        self.peekSavedContentOffset = active.zoomScrollView.contentOffset;
        self.isFullPagePeeking = YES;
        [active.zoomScrollView setZoomScale:1.0 animated:YES];
        [self syncInteractiveScrollEnabled];
        [self updatePeekButtonAppearance];
    }
}

#pragma mark - Proportional Manual Crop Overlay (Odd / Even / Both)

- (void)presentManualCropOverlay {
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0 || self.cropOverlayView != nil) return;
    [self setInkModeActive:NO animated:NO];
    [self dismissLinkPopover];
    [self.chrome setHUDVisible:NO animated:NO];

    CGRect fullRect = [self.pdfDoc mediaBoxForPage:self.currentPage];
    if (CGRectIsEmpty(fullRect)) return;

    CGSize previewMax = CGSizeMake(MIN(768.0, CGRectGetWidth(self.view.bounds)),
                                   MIN(1024.0, CGRectGetHeight(self.view.bounds)));
    UIImage *fullPageImg = [self.pdfDoc renderUnderlayForPage:self.currentPage
                                                     cropRect:fullRect
                                                   targetSize:previewMax
                                                enhanceConfig:K93ScanEnhanceConfigFromSettings(self.settings)];

    K93PDFPageSlotView *active = [self activeSlotView];
    CGRect curBaseCrop = (active && !CGRectIsEmpty(active.renderedBaseCropRect)) ? active.renderedBaseCropRect : fullRect;
    K93NormRect initialNorm = [self normalizedTopLeftRectForPDFCrop:curBaseCrop fullPageRect:fullRect];
    CGRect initialCGRect = CGRectMake((CGFloat)initialNorm.x, (CGFloat)initialNorm.y,
                                      (CGFloat)initialNorm.w, (CGFloat)initialNorm.h);

    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    K93CropOverlayView *overlay = [[K93CropOverlayView alloc] initWithFrame:self.view.bounds
                                                                  pageImage:fullPageImg
                                                      initialNormalizedCrop:initialCGRect
                                                                articleFlow:self.settings.articleFlow
                                                           readingDirection:self.settings.readingDirection
                                                                      theme:theme];
    overlay.pageNumberOneBased = self.currentPage + 1;
    __weak typeof(self) weakSelf = self;
    overlay.onApplyCrop = ^(CGRect normCrop, K93CropApplyTarget target) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        int modeVal = (int)s.settings.pdfCropMode;
        CGRect curOdd = s.settings.oddCropRect;
        CGRect curEven = s.settings.evenCropRect;
        K93NormRect oddN = { (double)curOdd.origin.x, (double)curOdd.origin.y,
                             (double)curOdd.size.width, (double)curOdd.size.height };
        K93NormRect evenN = { (double)curEven.origin.x, (double)curEven.origin.y,
                              (double)curEven.size.width, (double)curEven.size.height };
        K93NormRect pickedN = { (double)normCrop.origin.x, (double)normCrop.origin.y,
                                (double)normCrop.size.width, (double)normCrop.size.height };
        k93_crop_apply_target((int)target, pickedN, &modeVal, &oddN, &evenN);
        s.settings.pdfCropMode = (K93PDFCropMode)modeVal;
        s.settings.cropMode = modeVal;
        s.settings.oddCropRect = k93_crop_norm_rect_is_valid(oddN)
            ? CGRectMake((CGFloat)oddN.x, (CGFloat)oddN.y, (CGFloat)oddN.w, (CGFloat)oddN.h)
            : CGRectZero;
        s.settings.evenCropRect = k93_crop_norm_rect_is_valid(evenN)
            ? CGRectMake((CGFloat)evenN.x, (CGFloat)evenN.y, (CGFloat)evenN.w, (CGFloat)evenN.h)
            : CGRectZero;
        [[K93Database sharedDatabase] updatePDFCropMode:s.settings.cropMode
                                                oddCrop:s.settings.oddCrop
                                               evenCrop:s.settings.evenCrop
                                              forBookId:s.book.bookId];
        [[K93Database sharedDatabase] saveSettings:s.settings];
        [s dismissManualCropOverlay];
        [s.pdfDoc invalidatePreheatCache];
        s.articleFlowStep = 0;
        s.forceResetZoomOnNextBind = YES;
        [s.pageStage rebindResidentPages];
        s.forceResetZoomOnNextBind = NO;
        [s afterCurrentPageChangedAnimatedFlow:NO];
    };
    overlay.onResetCrop = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.settings.pdfCropMode = K93PDFCropModeFitPage;
        s.settings.cropMode = K93PDFCropModeFitPage;
        s.settings.oddCropRect = CGRectZero;
        s.settings.evenCropRect = CGRectZero;
        [[K93Database sharedDatabase] updatePDFCropMode:s.settings.cropMode
                                                oddCrop:@""
                                               evenCrop:@""
                                              forBookId:s.book.bookId];
        [[K93Database sharedDatabase] saveSettings:s.settings];
        [s dismissManualCropOverlay];
        [s.pdfDoc invalidatePreheatCache];
        s.articleFlowStep = 0;
        s.forceResetZoomOnNextBind = YES;
        [s.pageStage rebindResidentPages];
        s.forceResetZoomOnNextBind = NO;
        [s afterCurrentPageChangedAnimatedFlow:NO];
    };
    overlay.onCancel = ^{
        [weakSelf dismissManualCropOverlay];
    };

    self.chrome.tapRecognizer.enabled = NO;
    self.cropOverlayView = overlay;
    [self.view addSubview:overlay];
    [self syncInteractiveScrollEnabled];
    [self updatePeekButtonAppearance];
}

- (void)dismissManualCropOverlay {
    if (self.cropOverlayView) {
        [self.cropOverlayView removeFromSuperview];
        self.cropOverlayView = nil;
    }
    self.chrome.tapRecognizer.enabled = YES;
    [self syncInteractiveScrollEnabled];
    [self updatePeekButtonAppearance];
}

#pragma mark - PDF Internal Hyperlink & Footnote Quick-Peek Popover (360x220pt Flat 1px)

- (nullable K93PDFLink *)pdfLinkAtPointInActiveContainer:(CGPoint)pt {
    K93PDFPageSlotView *active = [self activeSlotView];
    if (!self.pdfDoc || !active || CGRectIsEmpty(active.renderedFullPageRect) || CGRectIsEmpty(active.renderedBaseCropRect)) {
        return nil;
    }
    CGSize containerSz = active.pageContainerView.bounds.size;
    if (containerSz.width <= 1.0 || containerSz.height <= 1.0) return nil;

    K93NormRect baseNorm = [self normalizedTopLeftRectForPDFCrop:active.renderedBaseCropRect
                                                    fullPageRect:active.renderedFullPageRect];
    NSArray<K93PDFLink *> *links = [self.pdfDoc linksForPage:self.currentPage];
    if (links.count == 0) return nil;

    CGFloat padPts = 10.0 / fmax(1.0, active.zoomScrollView.zoomScale);
    for (K93PDFLink *link in links) {
        CGRect nr = link.normalizedRect;
        CGFloat lx = (CGFloat)((nr.origin.x - baseNorm.x) / baseNorm.w) * containerSz.width;
        CGFloat ly = (CGFloat)((nr.origin.y - baseNorm.y) / baseNorm.h) * containerSz.height;
        CGFloat lw = (CGFloat)(nr.size.width / baseNorm.w) * containerSz.width;
        CGFloat lh = (CGFloat)(nr.size.height / baseNorm.h) * containerSz.height;
        CGRect hitRect = CGRectInset(CGRectMake(lx, ly, lw, lh), -padPts, -padPts);
        if (CGRectContainsPoint(hitRect, pt)) {
            return link;
        }
    }
    return nil;
}

- (void)handleLinkTap:(UITapGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateEnded) return;
    if (self.cropOverlayView != nil || [self isSettingsCardPresented]) return;
    K93PDFPageSlotView *active = [self activeSlotView];
    if (!active) return;
    CGPoint pt = [gr locationInView:active.pageContainerView];
    K93PDFLink *link = [self pdfLinkAtPointInActiveContainer:pt];
    if (link) {
        CGPoint anchorInView = [gr locationInView:self.view];
        [self showQuickPeekPopoverForLink:link nearPoint:anchorInView];
    }
}

- (void)layoutLinkPopoverCardInBounds:(CGRect)bounds {
    if (!self.linkPopoverCard) return;
    CGFloat w = MIN(kK93LinkPopoverWidth, CGRectGetWidth(bounds) - 32.0);
    CGFloat h = MIN(kK93LinkPopoverHeight, CGRectGetHeight(bounds) - 64.0);
    CGRect f = self.linkPopoverCard.frame;
    CGFloat x = MAX(16.0, MIN(CGRectGetWidth(bounds) - w - 16.0, f.origin.x));
    CGFloat y = MAX(32.0, MIN(CGRectGetHeight(bounds) - h - 32.0, f.origin.y));
    self.linkPopoverCard.frame = CGRectMake(floor(x), floor(y), floor(w), floor(h));
}

- (void)showQuickPeekPopoverForLink:(K93PDFLink *)link nearPoint:(CGPoint)tapPoint {
    [self dismissLinkPopover];
    if (!self.pdfDoc || link.targetPageIndex < 0 || link.targetPageIndex >= self.pdfDoc.pageCount) {
        return;
    }
    self.pendingPopoverLink = link;

    CGRect targetFull = [self.pdfDoc mediaBoxForPage:link.targetPageIndex];
    if (CGRectIsEmpty(targetFull)) return;

    CGFloat cropFracH = 0.34;
    CGFloat cropFracW = 0.94;
    CGFloat topNormY = link.hasTargetPoint ? fmax(0.0, fmin(1.0 - cropFracH, link.targetNormalizedPoint.y - 0.04)) : 0.0;
    CGFloat leftNormX = link.hasTargetPoint ? fmax(0.0, fmin(1.0 - cropFracW, link.targetNormalizedPoint.x - 0.04)) : 0.03;

    CGFloat pdfX = leftNormX * targetFull.size.width;
    CGFloat pdfW = cropFracW * targetFull.size.width;
    CGFloat pdfH = cropFracH * targetFull.size.height;
    CGFloat pdfY = (1.0 - (topNormY + cropFracH)) * targetFull.size.height;
    CGRect previewCrop = CGRectIntersection(CGRectMake(pdfX, pdfY, pdfW, pdfH), targetFull);
    if (CGRectIsEmpty(previewCrop)) previewCrop = targetFull;

    UIImage *previewImg = [self.pdfDoc renderUnderlayForPage:link.targetPageIndex
                                                    cropRect:previewCrop
                                                  targetSize:CGSizeMake(kK93LinkPopoverWidth - 20.0, 126.0)
                                               enhanceConfig:K93ScanEnhanceConfigFromSettings(self.settings)];

    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    CGFloat px = k93_pdfReaderOnePx();
    CGRect bounds = self.view.bounds;

    UIView *backdrop = [[UIView alloc] initWithFrame:bounds];
    backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.20];
    UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissLinkPopover)];
    dismissTap.delegate = self;
    [backdrop addGestureRecognizer:dismissTap];

    CGFloat w = MIN(kK93LinkPopoverWidth, CGRectGetWidth(bounds) - 32.0);
    CGFloat h = MIN(kK93LinkPopoverHeight, CGRectGetHeight(bounds) - 64.0);
    CGFloat x = MAX(16.0, MIN(CGRectGetWidth(bounds) - w - 16.0, tapPoint.x - w * 0.5));
    CGFloat y = (tapPoint.y > CGRectGetHeight(bounds) * 0.5)
        ? MAX(32.0, tapPoint.y - h - 20.0)
        : MIN(CGRectGetHeight(bounds) - h - 32.0, tapPoint.y + 20.0);

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(floor(x), floor(y), floor(w), floor(h))];
    card.backgroundColor = theme.elevatedColor;
    card.opaque = YES;
    card.layer.cornerRadius = 8.0;
    card.layer.borderWidth = px;
    card.layer.borderColor = theme.hairlineColor.CGColor;
    [backdrop addSubview:card];

    UILabel *hdr = [[UILabel alloc] initWithFrame:CGRectMake(12.0, 0.0, w - 68.0, 36.0)];
    hdr.text = [NSString stringWithFormat:@"Footnote / Link Preview (p. %ld)", (long)(link.targetPageIndex + 1)];
    hdr.font = [UIFont boldSystemFontOfSize:13.0];
    hdr.textColor = theme.inkColor;
    [card addSubview:hdr];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(w - 56.0, 0.0, 48.0, 36.0);
    [closeBtn setTitle:@"Close" forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont systemFontOfSize:13.0];
    [closeBtn setTitleColor:theme.mutedColor forState:UIControlStateNormal];
    [closeBtn addTarget:self action:@selector(dismissLinkPopover) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:closeBtn];

    UIView *topLine = [[UIView alloc] initWithFrame:CGRectMake(0.0, 36.0, w, px)];
    topLine.backgroundColor = theme.hairlineColor;
    [card addSubview:topLine];

    UIImageView *imgView = [[UIImageView alloc] initWithFrame:CGRectMake(10.0, 44.0, w - 20.0, h - 102.0)];
    imgView.image = previewImg;
    imgView.contentMode = UIViewContentModeScaleAspectFit;
    imgView.backgroundColor = theme.canvasColor;
    imgView.layer.borderWidth = px;
    imgView.layer.borderColor = theme.hairlineColor.CGColor;
    [card addSubview:imgView];

    UIButton *jumpBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    jumpBtn.frame = CGRectMake(10.0, h - 50.0, w - 20.0, 42.0);
    [jumpBtn setTitle:[NSString stringWithFormat:@"Jump to Page %ld", (long)(link.targetPageIndex + 1)]
             forState:UIControlStateNormal];
    jumpBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14.0];
    jumpBtn.backgroundColor = theme.accentColor;
    [jumpBtn setTitleColor:theme.onAccentButtonColor forState:UIControlStateNormal];
    jumpBtn.layer.cornerRadius = 6.0;
    [jumpBtn addTarget:self action:@selector(handleJumpToPendingLink) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:jumpBtn];

    self.chrome.tapRecognizer.enabled = NO;
    self.linkPopoverBackdrop = backdrop;
    self.linkPopoverCard = card;
    [self.view addSubview:backdrop];
    [self syncInteractiveScrollEnabled];
    [self updatePeekButtonAppearance];
}

- (void)handleJumpToPendingLink {
    K93PDFLink *link = self.pendingPopoverLink;
    if (!link) {
        [self dismissLinkPopover];
        return;
    }
    NSInteger target = link.targetPageIndex;
    [self dismissLinkPopover];
    [self goToPage:target recordBackStack:YES animated:NO];
}

- (void)dismissLinkPopover {
    self.pendingPopoverLink = nil;
    if (self.linkPopoverBackdrop) {
        [self.linkPopoverBackdrop removeFromSuperview];
        self.linkPopoverBackdrop = nil;
        self.linkPopoverCard = nil;
    }
    if (self.cropOverlayView == nil) {
        self.chrome.tapRecognizer.enabled = YES;
    }
    [self syncInteractiveScrollEnabled];
    [self updatePeekButtonAppearance];
}

#pragma mark - Double-Tap Zoom & Gesture Delegation

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    UIView *v = touch.view;
    if (self.linkPopoverBackdrop != nil && gestureRecognizer.view == self.linkPopoverBackdrop) {
        if ([v isDescendantOfView:self.linkPopoverCard]) {
            return NO;
        }
        return YES;
    }
    if (gestureRecognizer == self.inkDrawRecognizer) {
        if (!self.inkModeActive || [self isSettingsCardPresented] || self.cropOverlayView != nil || self.linkPopoverBackdrop != nil) {
            return NO;
        }
        if (self.pageStage.turnMode == K93PageTurnModeScroll) {
            CGPoint ptInStage = [touch locationInView:self.pageStage.stageView];
            if (ptInStage.y < self.pageStage.continuousScrollTopInset) {
                return NO;
            }
        }
        if ([v isDescendantOfView:self.pageStage.zoomResetBadgeButton] ||
            [v isDescendantOfView:self.inkToolbarView]) {
            return NO;
        }
        return YES;
    }
    if (gestureRecognizer == self.doubleTapRecognizer || gestureRecognizer == self.linkTapRecognizer) {
        if (self.inkModeActive || [self isSettingsCardPresented] || self.cropOverlayView != nil || self.linkPopoverBackdrop != nil) {
            return NO;
        }
        if ([v isKindOfClass:[UIControl class]] ||
            [v isDescendantOfView:self.peekButton] ||
            [v isDescendantOfView:self.pageStage.zoomResetBadgeButton] ||
            [v isDescendantOfView:self.inkToolbarView]) {
            return NO;
        }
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

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if (gestureRecognizer == self.inkDrawRecognizer || otherGestureRecognizer == self.inkDrawRecognizer) {
        UIGestureRecognizer *other = (gestureRecognizer == self.inkDrawRecognizer) ? otherGestureRecognizer : gestureRecognizer;
        if ([other isKindOfClass:[UIPinchGestureRecognizer class]] ||
            [other isKindOfClass:[UIPanGestureRecognizer class]]) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer == self.linkTapRecognizer) {
        if (self.inkModeActive || self.cropOverlayView != nil || self.linkPopoverBackdrop != nil || [self isSettingsCardPresented]) {
            return NO;
        }
        K93PDFPageSlotView *active = [self activeSlotView];
        if (!active) return NO;
        CGPoint pt = [gestureRecognizer locationInView:active.pageContainerView];
        return ([self pdfLinkAtPointInActiveContainer:pt] != nil);
    }
    return YES;
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)gr {
    if (self.inkModeActive || [self isSettingsCardPresented] || self.cropOverlayView != nil) return;

    [self dismissLinkPopover];
    [self.pdfDoc cancelPendingPreheat];
    self.isFullPagePeeking = NO;

    if (self.pageStage.turnMode == K93PageTurnModeScroll) {
        if (self.pageStage.continuousZoomScale > 1.05) {
            [self.pageStage resetContinuousZoomAnimated:YES];
        } else {
            CGPoint ptInStage = [gr locationInView:self.pageStage.stageView];
            [self.pageStage setContinuousZoomScale:2.5 aroundStagePoint:ptInStage animated:YES];
        }
        return;
    }

    K93PDFPageSlotView *active = [self activeSlotView];
    if (!active) return;

    UIScrollView *sv = active.zoomScrollView;
    if (sv.zoomScale > 1.05) {
        [sv setZoomScale:1.0 animated:YES];
    } else {
        CGPoint pt = [gr locationInView:active.pageContainerView];
        CGFloat zoomScale = 2.5;
        CGSize viewSize = sv.bounds.size;
        CGSize targetSize = CGSizeMake(viewSize.width / zoomScale, viewSize.height / zoomScale);
        CGSize pageSize = active.pageContainerView.bounds.size;
        CGFloat clampedX = MAX(0.0, MIN(pt.x, pageSize.width));
        CGFloat clampedY = MAX(0.0, MIN(pt.y, pageSize.height));
        CGFloat originX = clampedX - targetSize.width * 0.5;
        CGFloat originY = clampedY - targetSize.height * 0.5;
        originX = (pageSize.width > targetSize.width)
            ? MAX(0.0, MIN(originX, pageSize.width - targetSize.width))
            : (pageSize.width - targetSize.width) * 0.5;
        originY = (pageSize.height > targetSize.height)
            ? MAX(0.0, MIN(originY, pageSize.height - targetSize.height))
            : (pageSize.height - targetSize.height) * 0.5;
        [sv zoomToRect:CGRectMake(originX, originY, targetSize.width, targetSize.height) animated:YES];
    }
}

#pragma mark - Settings Application Helper

- (void)applyUpdatedSettings:(K93BookSettings *)updated {
    BOOL cropOrLayoutChanged = (self.settings.pdfCropMode != updated.pdfCropMode ||
                                ![(self.settings.oddCrop ?: @"") isEqualToString:(updated.oddCrop ?: @"")] ||
                                ![(self.settings.evenCrop ?: @"") isEqualToString:(updated.evenCrop ?: @"")] ||
                                self.settings.articleFlow != updated.articleFlow ||
                                self.settings.readingDirection != updated.readingDirection ||
                                self.settings.showFooter != updated.showFooter);
    BOOL themeChanged = (self.settings.themeMode != updated.themeMode);
    BOOL scanChanged = !K93ScanEnhanceConfigEqual(K93ScanEnhanceConfigFromSettings(self.settings),
                                                  K93ScanEnhanceConfigFromSettings(updated));
    self.settings = updated;
    self.chrome.footerVisible = updated.showFooter;
    self.chrome.rightToLeft = (updated.readingDirection == K93ReadingDirectionRTL);
    self.pageStage.rightToLeft = (updated.readingDirection == K93ReadingDirectionRTL);
    [[K93Database sharedDatabase] saveSettings:updated];
    if (themeChanged) {
        [K93Theme setSavedGlobalThemeMode:updated.themeMode];
    }
    if (cropOrLayoutChanged || themeChanged || scanChanged) {
        [self.pdfDoc invalidatePreheatCache];
    }
    if (cropOrLayoutChanged) {
        self.articleFlowStep = 0;
    }
    [self applyTheme];
    [self.view setNeedsLayout];
    self.forceResetZoomOnNextBind = cropOrLayoutChanged;
    [self.pageStage rebindResidentPages];
    self.forceResetZoomOnNextBind = NO;
    [self afterCurrentPageChangedAnimatedFlow:NO];
}

#pragma mark - K93ReaderChromeDelegate

- (BOOL)readerChromeShouldHandleGestures:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.inkModeActive || [self isSettingsCardPresented] || self.cropOverlayView != nil || self.linkPopoverBackdrop != nil) {
        return NO;
    }
    if (self.pageStage.turnMode == K93PageTurnModeScroll) {
        return YES;
    }
    if (self.settings.articleFlow != K93ArticleFlowModeOff && self.currentFlowPlan.count > 1 && !self.settings.zoomLock) {
        return YES;
    }
    K93PDFPageSlotView *active = [self activeSlotView];
    if (self.settings.zoomLock || (active && active.zoomScrollView.zoomScale > 1.05)) {
        return NO;
    }
    return YES;
}

- (void)readerChromeDidTapInk:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self setInkModeActive:!self.inkModeActive animated:YES];
}

- (void)readerChromeDidRequestPreviousPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.cropOverlayView != nil || self.linkPopoverBackdrop != nil) return;

    if (self.settings.articleFlow != K93ArticleFlowModeOff && self.currentFlowPlan.count > 1) {
        if (self.articleFlowStep > 0) {
            self.articleFlowStep -= 1;
            [self applyArticleFlowStepAnimated:YES];
            return;
        }
    }
    if (self.currentPage > 0) {
        [self.pdfDoc cancelPendingPreheat];
        NSInteger targetPage = self.currentPage - 1;
        NSInteger targetFlowStep = (self.settings.articleFlow != K93ArticleFlowModeOff) ? -1 : 0;
        BOOL anim = (self.pageStage.turnMode == K93PageTurnModeSlide);
        if (anim) {
            self.articleFlowStep = targetFlowStep;
            self.preserveArticleFlowStepOnNextStageChange = YES;
            [self.pageStage goToPageIndex:targetPage animated:YES];
            if (self.pageStage.currentPageIndex == targetPage) {
                self.currentPage = targetPage;
                self.preserveArticleFlowStepOnNextStageChange = NO;
                [self afterCurrentPageChangedAnimatedFlow:NO];
            }
        } else {
            self.currentPage = targetPage;
            self.articleFlowStep = targetFlowStep;
            self.preserveArticleFlowStepOnNextStageChange = NO;
            [self.pageStage goToPageIndex:targetPage animated:NO];
            [self afterCurrentPageChangedAnimatedFlow:NO];
        }
    } else {
        [self.chrome showToastMessage:@"First page"];
    }
}

- (void)readerChromeDidRequestNextPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (self.cropOverlayView != nil || self.linkPopoverBackdrop != nil) return;

    if (self.settings.articleFlow != K93ArticleFlowModeOff && self.currentFlowPlan.count > 1) {
        if ((NSUInteger)(self.articleFlowStep + 1) < self.currentFlowPlan.count) {
            self.articleFlowStep += 1;
            [self applyArticleFlowStepAnimated:YES];
            return;
        }
    }
    if (self.pdfDoc && self.currentPage + 1 < self.pdfDoc.pageCount) {
        [self.pdfDoc cancelPendingPreheat];
        NSInteger targetPage = self.currentPage + 1;
        BOOL anim = (self.pageStage.turnMode == K93PageTurnModeSlide);
        if (anim) {
            self.articleFlowStep = 0;
            self.preserveArticleFlowStepOnNextStageChange = NO;
            [self.pageStage goToPageIndex:targetPage animated:YES];
            if (self.pageStage.currentPageIndex == targetPage) {
                self.currentPage = targetPage;
                [self afterCurrentPageChangedAnimatedFlow:NO];
            }
        } else {
            self.currentPage = targetPage;
            self.articleFlowStep = 0;
            self.preserveArticleFlowStepOnNextStageChange = NO;
            [self.pageStage goToPageIndex:targetPage animated:NO];
            [self afterCurrentPageChangedAnimatedFlow:NO];
        }
    } else {
        [self.chrome showToastMessage:@"Last page"];
    }
}

- (void)readerChrome:(K93ReaderChrome *)chrome didScrubToPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    [self goToPage:pageIndex recordBackStack:NO animated:NO];
}

- (nullable NSString *)readerChrome:(K93ReaderChrome *)chrome previewSubtitleForPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    NSString *title = [self outlineTitleForPage:pageIndex];
    return title.length > 0 ? title : nil;
}

- (void)readerChromeDidRequestGoToPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0) return;
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    __weak typeof(self) weakSelf = self;
    [K93ReaderChrome presentGoToPagePromptFrom:self
                                   currentPage:self.currentPage
                                    totalPages:self.pdfDoc.pageCount
                                         theme:theme
                                     onConfirm:^(NSInteger pageIndex) {
        [weakSelf goToPage:pageIndex recordBackStack:YES animated:NO];
    }];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didSelectThemeMode:(K93ThemeMode)themeMode {
    (void)chrome;
    if (self.settings.themeMode == themeMode) return;
    K93BookSettings *updated = [self.settings copy];
    updated.themeMode = themeMode;
    [self applyUpdatedSettings:updated];
}

- (void)readerChromeDidTapSearch:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self.chrome showToastMessage:@"Text search is for reflowable books"];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didToggleHUD:(BOOL)visible {
    (void)chrome;
    (void)visible;
    [self updatePeekButtonAppearance];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)readerChromeDidTapBack:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self persistProgress];
    [self.pdfDoc cancelPendingPreheat];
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
        [[K93TOCBookmarksViewController alloc] initWithTOCItems:(self.pdfDoc.tableOfContents ?: @[])
                                                      bookmarks:[db bookmarksForBookId:self.book.bookId]
                                                     highlights:[db highlightsForBookId:self.book.bookId]
                                                  searchEnabled:NO];
    tocVC.theme = [K93Theme themeForMode:self.settings.themeMode];
    tocVC.currentPageIndex = self.currentPage;
    tocVC.initialSegmentIndex = 0;
    __weak typeof(self) weakSelf = self;
    tocVC.onSelectTOCItem = ^(K93TOCItem *item) {
        if (item.pageIndex >= 0) [weakSelf goToPage:item.pageIndex recordBackStack:YES animated:NO];
    };
    tocVC.onSelectBookmark = ^(K93Bookmark *bm) {
        [weakSelf goToPage:bm.pageIndex recordBackStack:YES animated:NO];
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
    __weak typeof(self) weakSelf = self;
    [K93LineGuideOverlayView presentLevelMenuFrom:self
                                     currentLevel:self.lineGuideOverlay.level
                                       sourceView:self.view
                                       sourceRect:[self.chrome moreButtonRectInHostView]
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

- (void)readerChromeDidTapManualCrop:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self presentManualCropOverlay];
}

- (void)readerChromeDidTapArticleFlow:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    K93ArticleFlowMode cur = self.settings.articleFlow;
    __weak typeof(self) weakSelf = self;
    NSArray<K93MenuAction *> *actions = @[
        [K93MenuAction actionWithTitle:@"Off (Full Page)" subtitle:nil style:K93MenuActionStyleDefault checked:(cur == K93ArticleFlowModeOff) handler:^{
            K93BookSettings *u = [weakSelf.settings copy];
            u.articleFlow = K93ArticleFlowModeOff;
            [weakSelf applyUpdatedSettings:u];
        }],
        [K93MenuAction actionWithTitle:@"2-Column Flow" subtitle:@"Step column by column" style:K93MenuActionStyleDefault checked:(cur == K93ArticleFlowModeTwoColumn) handler:^{
            K93BookSettings *u = [weakSelf.settings copy];
            u.articleFlow = K93ArticleFlowModeTwoColumn;
            [weakSelf applyUpdatedSettings:u];
        }],
        [K93MenuAction actionWithTitle:@"Quadrant Flow" subtitle:@"4-quadrant zoomed reading" style:K93MenuActionStyleDefault checked:(cur == K93ArticleFlowModeQuadrant) handler:^{
            K93BookSettings *u = [weakSelf.settings copy];
            u.articleFlow = K93ArticleFlowModeQuadrant;
            [weakSelf applyUpdatedSettings:u];
        }],
        [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]
    ];
    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"Article Flow"
                                     message:@"Guided zoom sequence for multi-column PDFs."
                                     actions:actions
                                  sourceView:self.view
                                  sourceRect:[self.chrome moreButtonRectInHostView]
                                       theme:theme];
}

- (void)readerChromeDidTapScanEnhance:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93CustomizeSheetViewController *sheet = [[K93CustomizeSheetViewController alloc] initWithSettings:self.settings
                                                                                                  mode:K93SettingsPanelModePDF];
    sheet.scrollToDocumentToolsOnAppear = YES;
    sheet.pageTurnMode = self.pageStage.turnMode;
    sheet.showProgressBar = self.chrome.showProgressBar;
    sheet.tapProfile = self.chrome.tapProfile;
    sheet.rightEdgeGesture = self.chrome.rightEdgeGesture;
    __weak typeof(self) weakSelf = self;
    sheet.onRequestManualCrop = ^{
        [weakSelf presentManualCropOverlay];
    };
    sheet.onResetStudySettings = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [[K93Database sharedDatabase] updateScanContrast:1.0
                                               whiteClip:255
                                             inkBoldness:K93InkBoldnessOff
                                               forBookId:s.book.bookId];
        [K93ScanEnhancer releaseScratchBuffers];
    };
    sheet.onPageTurnModeChanged = ^(K93PageTurnMode mode) {
        [K93PageStageController setSavedPageTurnMode:mode];
        [weakSelf applyPageTurnModeTransition:mode];
    };
    sheet.onSettingsChanged = ^(K93BookSettings *updated) {
        [weakSelf applyUpdatedSettings:updated];
    };
    [sheet presentFromViewController:self];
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
    panel.pageTurnMode = self.pageStage.turnMode;
    panel.lineGuideLevel = self.lineGuideOverlay.level;
    panel.tapProfile = self.chrome.tapProfile;
    panel.rightEdgeGesture = self.chrome.rightEdgeGesture;

    __weak typeof(self) weakSelf = self;
    panel.onProgressBarChanged = ^(BOOL showProgressBar) {
        weakSelf.chrome.showProgressBar = showProgressBar;
    };
    panel.onPageTurnModeChanged = ^(K93PageTurnMode mode) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [K93PageStageController setSavedPageTurnMode:mode];
        [s applyPageTurnModeTransition:mode];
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
    panel.onRequestManualCrop = ^{
        [weakSelf presentManualCropOverlay];
    };
    panel.onResetStudySettings = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [[K93Database sharedDatabase] updateScanContrast:1.0
                                               whiteClip:255
                                             inkBoldness:K93InkBoldnessOff
                                               forBookId:s.book.bookId];
        [K93ScanEnhancer releaseScratchBuffers];
    };
    panel.onSettingsChanged = ^(K93BookSettings *updated) {
        [weakSelf applyUpdatedSettings:updated];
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
            if (!s || !s.pdfDoc || s.pdfDoc.pageCount <= 0) return;
            double pct = (double)(s.currentPage + 1) / (double)s.pdfDoc.pageCount;
            NSString *progStr = [NSString stringWithFormat:@"%ld", (long)(s.currentPage + 1)];
            [sync pushProgressForFileAtPath:s.book.filePath
                             progressString:progStr
                                 percentage:pct
                                 completion:^(BOOL ok, NSError * _Nullable err) {
                [s.chrome showToastMessage:(ok ? @"Sync pushed" : (err.localizedDescription ?: @"Sync failed"))];
            }];
        }],
        [K93MenuAction actionWithTitle:@"Pull Progress" style:K93MenuActionStyleDefault handler:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || !s.pdfDoc || s.pdfDoc.pageCount <= 0) return;
            [sync pullProgressForFileAtPath:s.book.filePath completion:^(K93KoSyncProgress * _Nullable remote, NSError * _Nullable err) {
                if (err || !remote) {
                    [s.chrome showToastMessage:(err.localizedDescription ?: @"No remote progress")];
                    return;
                }
                NSInteger target = (NSInteger)llround(remote.percentage * (double)(s.pdfDoc.pageCount - 1));
                [s goToPage:target recordBackStack:YES animated:NO];
                [s.chrome showToastMessage:[NSString stringWithFormat:@"Pulled %.0f%% (%@)",
                                            remote.percentage * 100.0, remote.deviceName]];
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

- (void)readerChromeDidTapDictionary:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdDictionary]) return;
    [K93DictionaryViewController presentFromViewController:self
                                               initialWord:nil
                                                 themeMode:self.settings.themeMode];
}

@end
