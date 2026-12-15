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
#import "K93TOCBookmarksViewController.h"
#import "K93KoSyncClient.h"
#import "K93ModuleRegistry.h"
#import "K93DictionaryViewController.h"
#import "K93MemoryCoordinator.h"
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

@interface K93PDFReaderViewController () <UIScrollViewDelegate, UIGestureRecognizerDelegate, K93ReaderChromeDelegate>
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, strong, nullable) K93PDFDocument *pdfDoc;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *pageContainerView;
@property (nonatomic, strong) UIImageView *underlayImageView;
@property (nonatomic, strong, nullable) K93TiledPDFView *tiledPDFView;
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

/* Page, Article Flow & render tracking */
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, assign) NSInteger articleFlowStep; /* 0..plan.count-1, or -1 for last step */
@property (nonatomic, assign) K93ArticleFlowPlan currentFlowPlan;
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, assign) CGRect currentCropRect;
@property (nonatomic, assign) CGRect renderedFullPageRect;
@property (nonatomic, assign) NSInteger renderedPage;
@property (nonatomic, assign) CGRect renderedBaseCropRect;
@property (nonatomic, assign) CGSize renderedViewportSize;
@property (nonatomic, assign) CGSize renderedTargetFrameSize;
@property (nonatomic, assign) K93PDFCropMode renderedCropMode;
@property (nonatomic, assign) CGRect renderedOddNormCrop;
@property (nonatomic, assign) CGRect renderedEvenNormCrop;
@property (nonatomic, assign) K93ScanEnhanceConfig renderedEnhanceConfig;
@property (nonatomic, assign) K93ArticleFlowMode renderedArticleFlow;
@end

@implementation K93PDFReaderViewController

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _book = [book copy];
        _currentPage = MAX(0, book.currentPage);
        _articleFlowStep = 0;
        _renderedPage = -1;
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

    self.pdfDoc = [[K93PDFDocument alloc] initWithFilePath:self.book.filePath];
    if (self.pdfDoc && self.pdfDoc.pageCount > 0) {
        if (self.currentPage >= self.pdfDoc.pageCount) {
            self.currentPage = self.pdfDoc.pageCount - 1;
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

    /* Fast 1x underlay eliminates white flash while CATiledLayer paints crisp vector tiles. */
    self.underlayImageView = [[UIImageView alloc] initWithFrame:self.pageContainerView.bounds];
    self.underlayImageView.contentMode = UIViewContentModeScaleToFill;
    self.underlayImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.underlayImageView.userInteractionEnabled = NO;
    [self.pageContainerView addSubview:self.underlayImageView];

    self.doubleTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    self.doubleTapRecognizer.numberOfTapsRequired = 2;
    self.doubleTapRecognizer.delegate = self;
    [self.scrollView addGestureRecognizer:self.doubleTapRecognizer];

    self.linkTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleLinkTap:)];
    self.linkTapRecognizer.numberOfTapsRequired = 1;
    self.linkTapRecognizer.delegate = self;
    [self.linkTapRecognizer requireGestureRecognizerToFail:self.doubleTapRecognizer];
    [self.scrollView addGestureRecognizer:self.linkTapRecognizer];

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
        [self.chrome.tapRecognizer requireGestureRecognizerToFail:self.linkTapRecognizer];
    }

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

    [self applyTheme];
    [self updatePeekButtonAppearance];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    if (self.pdfDoc && self.renderedPage == self.currentPage &&
        self.scrollView.zoomScale <= 1.05 &&
        self.lastViewportSize.width >= 10.0 && self.lastViewportSize.height >= 10.0) {
        [self.pdfDoc preheatNeighborsForPage:self.currentPage
                                viewportSize:self.lastViewportSize
                                    cropMode:self.settings.pdfCropMode
                                 oddNormCrop:self.settings.oddCropRect
                                evenNormCrop:self.settings.evenCropRect
                               enhanceConfig:K93ScanEnhanceConfigFromSettings(self.settings)];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self persistProgress];
    [self.pdfDoc cancelPendingPreheat];
    [self.pdfDoc clearCache];
    [K93ScanEnhancer releaseScratchBuffers];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) {
        [self.tiledPDFView invalidate];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.tiledPDFView invalidate];
    self.tiledPDFView = nil;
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
}

- (void)handleEvictPageCacheNotification:(NSNotification *)note {
    (void)note;
    [self.pdfDoc cancelPendingPreheat];
    [self.pdfDoc clearCache];
    [K93ScanEnhancer releaseScratchBuffers];
}

- (void)handleResetTiledZoomNotification:(NSNotification *)note {
    (void)note;
    [self.pdfDoc cancelPendingPreheat];
    [self.pdfDoc clearCache];
    [K93ScanEnhancer releaseScratchBuffers];
    /* Safely reset zoom scale without ever clearing tiled layer backing store */
    dispatch_async(dispatch_get_main_queue(), ^{
        self.isFullPagePeeking = NO;
        if (self.scrollView.zoomScale > 1.01) {
            [self.scrollView setZoomScale:1.0 animated:NO];
            [self centerPageContainerView];
        }
        [self updatePeekButtonAppearance];
    });
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat footerH = self.settings.showFooter ? 24.0 : 0.0;
    CGRect contentFrame = CGRectMake(0.0, 0.0, CGRectGetWidth(bounds), MAX(100.0, CGRectGetHeight(bounds) - footerH));
    self.scrollView.frame = contentFrame;
    [self.chrome layoutInBounds:bounds];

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
        [self renderCurrentPageResetZoom:YES];
    }
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.backgroundColor;
    self.scrollView.backgroundColor = theme.backgroundColor;
    self.pageContainerView.backgroundColor = theme.backgroundColor;
    [self.chrome applyTheme:theme];
    [self.cropOverlayView applyTheme:theme];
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

    K93NormRect baseNorm = [self normalizedTopLeftRectForPDFCrop:self.renderedBaseCropRect
                                                    fullPageRect:self.renderedFullPageRect];
    if (baseNorm.w <= 1e-4 || baseNorm.h <= 1e-4) return;

    K93NormRect stepNorm = self.currentFlowPlan.rects[(size_t)self.articleFlowStep];
    CGSize pageSize = self.pageContainerView.bounds.size;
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
    [self.scrollView zoomToRect:zoomRect animated:animated];
    [self centerPageContainerView];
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
            ? [NSString stringWithFormat:@"%@ - %@", chapterTitle, tag]
            : tag;
    }
    [self.chrome updatePageIndex:self.currentPage
                      totalPages:self.pdfDoc.pageCount
                    chapterTitle:chapterTitle];
}

#pragma mark - Page Rendering

- (void)renderCurrentPageResetZoom:(BOOL)resetZoom {
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0) return;

    CGSize viewport = self.scrollView.bounds.size;
    if (viewport.width < 10.0 || viewport.height < 10.0) return;

    K93ScanEnhanceConfig enhanceCfg = K93ScanEnhanceConfigFromSettings(self.settings);
    CGRect activeOddNorm = self.settings.oddCropRect;
    CGRect activeEvenNorm = self.settings.evenCropRect;

    /* Promote previous page's already-rendered 1x underlay as neighbor when stepping +/-1 page. */
    if (self.renderedPage >= 0 && labs(self.currentPage - self.renderedPage) == 1 &&
        self.underlayImageView.image != nil && !CGRectIsEmpty(self.renderedBaseCropRect) &&
        CGSizeEqualToSize(self.renderedViewportSize, viewport) &&
        self.renderedCropMode == self.settings.pdfCropMode &&
        CGRectEqualToRect(self.renderedOddNormCrop, activeOddNorm) &&
        CGRectEqualToRect(self.renderedEvenNormCrop, activeEvenNorm) &&
        K93ScanEnhanceConfigEqual(self.renderedEnhanceConfig, enhanceCfg)) {
        [self.pdfDoc seedPreheatUnderlay:self.underlayImageView.image
                                cropRect:self.renderedBaseCropRect
                                 forPage:self.renderedPage
                            viewportSize:viewport
                                cropMode:self.settings.pdfCropMode
                             oddNormCrop:activeOddNorm
                            evenNormCrop:activeEvenNorm
                           enhanceConfig:enhanceCfg];
    }

    /* 1. Try instant zero-stall hit from background (page+/-1) pre-heat cache first. */
    CGRect baseCrop = CGRectZero;
    UIImage *underlay = [self.pdfDoc preheatedUnderlayForPage:self.currentPage
                                                 viewportSize:viewport
                                                     cropMode:self.settings.pdfCropMode
                                                  oddNormCrop:activeOddNorm
                                                 evenNormCrop:activeEvenNorm
                                                enhanceConfig:enhanceCfg
                                                  outCropRect:&baseCrop];

    CGRect fullPageRect = [self.pdfDoc mediaBoxForPage:self.currentPage];
    if (CGRectIsEmpty(baseCrop)) {
        baseCrop = [self.pdfDoc cropRectForPage:self.currentPage
                                           mode:self.settings.pdfCropMode
                                    oddNormCrop:activeOddNorm
                                   evenNormCrop:activeEvenNorm];
        if (CGRectIsEmpty(baseCrop)) {
            baseCrop = fullPageRect;
        }
    }

    self.currentCropRect = baseCrop;

    CGSize targetFrameSize = [K93PDFDocument targetSizeForCropRect:baseCrop
                                                        inViewport:viewport
                                                          cropMode:self.settings.pdfCropMode];
    if (targetFrameSize.width < 1.0 || targetFrameSize.height < 1.0) {
        return;
    }

    if (underlay == nil) {
        underlay = [self.pdfDoc renderUnderlayForPage:self.currentPage
                                             cropRect:baseCrop
                                           targetSize:targetFrameSize
                                        enhanceConfig:enhanceCfg];
    }

    /* Fast in-place theme / scan-enhancement refresh when page & geometry haven't changed (keeps user's zoom!). */
    BOOL geometryUnchanged = (!resetZoom &&
                              self.tiledPDFView != nil &&
                              self.renderedPage == self.currentPage &&
                              CGRectEqualToRect(self.renderedBaseCropRect, baseCrop) &&
                              fabs(self.renderedTargetFrameSize.width - targetFrameSize.width) < 0.5 &&
                              fabs(self.renderedTargetFrameSize.height - targetFrameSize.height) < 0.5);

    if (geometryUnchanged) {
        self.underlayImageView.image = underlay;
        [self.tiledPDFView configureWithDocument:self.pdfDoc
                                       pageIndex:self.currentPage
                                        cropRect:baseCrop
                                   enhanceConfig:enhanceCfg];
    } else {
        if (self.tiledPDFView) {
            [self.tiledPDFView invalidate];
            [self.tiledPDFView removeFromSuperview];
            self.tiledPDFView = nil;
        }

        self.isFullPagePeeking = NO;
        if (self.scrollView.zoomScale != 1.0) {
            self.scrollView.zoomScale = 1.0;
        }

        self.pageContainerView.frame = CGRectMake(0.0, 0.0, targetFrameSize.width, targetFrameSize.height);
        self.underlayImageView.frame = self.pageContainerView.bounds;
        self.underlayImageView.image = underlay;

        K93TiledPDFView *tiled = [[K93TiledPDFView alloc] initWithFrame:self.pageContainerView.bounds
                                                               document:self.pdfDoc
                                                              pageIndex:self.currentPage
                                                               cropRect:baseCrop
                                                          enhanceConfig:enhanceCfg];
        tiled.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.pageContainerView addSubview:tiled];
        self.tiledPDFView = tiled;

        self.scrollView.contentSize = targetFrameSize;
        [self centerPageContainerView];
        self.scrollView.contentOffset = CGPointZero;
    }

    self.renderedPage = self.currentPage;
    self.renderedFullPageRect = fullPageRect;
    self.renderedBaseCropRect = baseCrop;
    self.renderedViewportSize = viewport;
    self.renderedTargetFrameSize = targetFrameSize;
    self.renderedCropMode = self.settings.pdfCropMode;
    self.renderedOddNormCrop = activeOddNorm;
    self.renderedEvenNormCrop = activeEvenNorm;
    self.renderedEnhanceConfig = enhanceCfg;
    self.renderedArticleFlow = self.settings.articleFlow;

    [self recomputeArticleFlowPlanForBaseCrop:baseCrop fullPage:fullPageRect viewport:viewport];
    if (!geometryUnchanged && self.settings.articleFlow != K93ArticleFlowModeOff && self.currentFlowPlan.count > 1) {
        [self applyArticleFlowStepAnimated:NO];
    }

    [self updateChapterChromeTitle];
    [self updateBookmarkIndicator];
    [self updatePeekButtonAppearance];
    [self persistProgress];

    if (self.scrollView.zoomScale <= 1.05) {
        [self.pdfDoc preheatNeighborsForPage:self.currentPage
                                viewportSize:viewport
                                    cropMode:self.settings.pdfCropMode
                                 oddNormCrop:self.settings.oddCropRect
                                evenNormCrop:self.settings.evenCropRect
                               enhanceConfig:enhanceCfg];
    } else {
        [self.pdfDoc cancelPendingPreheat];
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
    K93PDFNavSnapshot *snap = [[K93PDFNavSnapshot alloc] init];
    snap.pageIndex = self.currentPage;
    snap.zoomScale = self.scrollView.zoomScale;
    snap.contentOffset = self.scrollView.contentOffset;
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
    [self renderCurrentPageResetZoom:YES];

    if (snap.zoomScale > 1.05 && snap.zoomScale <= self.scrollView.maximumZoomScale) {
        self.scrollView.zoomScale = snap.zoomScale;
        [self centerPageContainerView];
        CGFloat maxX = MAX(0.0, self.scrollView.contentSize.width - CGRectGetWidth(self.scrollView.bounds));
        CGFloat maxY = MAX(0.0, self.scrollView.contentSize.height - CGRectGetHeight(self.scrollView.bounds));
        self.scrollView.contentOffset = CGPointMake(MAX(0.0, MIN(maxX, snap.contentOffset.x)),
                                                    MAX(0.0, MIN(maxY, snap.contentOffset.y)));
    }
    [self updatePeekButtonAppearance];
    [self refreshJumpBackPill];
}

- (void)goToPage:(NSInteger)pageIndex recordBackStack:(BOOL)recordBack {
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(pageIndex, self.pdfDoc.pageCount - 1));
    if (recordBack && clamped != self.currentPage) {
        [self pushCurrentLocationToBackStack];
    }
    if (clamped == self.currentPage && self.articleFlowStep == 0 &&
        self.underlayImageView.image != nil && self.tiledPDFView != nil) {
        return;
    }
    [self dismissLinkPopover];
    [self.pdfDoc cancelPendingPreheat];
    self.currentPage = clamped;
    self.articleFlowStep = 0;
    [self renderCurrentPageResetZoom:YES];
}

- (void)goToPage:(NSInteger)pageIndex {
    [self goToPage:pageIndex recordBackStack:NO];
}

- (BOOL)isSettingsCardPresented {
    K93SettingsPanel *panel = self.activeSettingsPanel;
    return (panel != nil && panel.parentViewController != nil);
}

#pragma mark - 52x52pt Top-Left Full-Page Peek

- (void)updatePeekButtonAppearance {
    BOOL shouldShow = (!self.chrome.isHUDVisible &&
                       self.cropOverlayView == nil &&
                       self.linkPopoverBackdrop == nil &&
                       (self.scrollView.zoomScale > 1.05 || self.isFullPagePeeking));
    self.peekButton.hidden = !shouldShow;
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

    if (self.isFullPagePeeking) {
        self.isFullPagePeeking = NO;
        CGFloat restoreZoom = MAX(1.0, MIN(self.peekSavedZoomScale, self.scrollView.maximumZoomScale));
        CGPoint restoreOffset = self.peekSavedContentOffset;
        [UIView animateWithDuration:0.22 animations:^{
            self.scrollView.zoomScale = restoreZoom;
            [self centerPageContainerView];
            CGFloat maxX = MAX(0.0, self.scrollView.contentSize.width - CGRectGetWidth(self.scrollView.bounds));
            CGFloat maxY = MAX(0.0, self.scrollView.contentSize.height - CGRectGetHeight(self.scrollView.bounds));
            self.scrollView.contentOffset = CGPointMake(MAX(0.0, MIN(maxX, restoreOffset.x)),
                                                        MAX(0.0, MIN(maxY, restoreOffset.y)));
        } completion:^(BOOL finished) {
            (void)finished;
            [self updatePeekButtonAppearance];
        }];
    } else if (self.scrollView.zoomScale > 1.05) {
        self.peekSavedZoomScale = self.scrollView.zoomScale;
        self.peekSavedContentOffset = self.scrollView.contentOffset;
        self.isFullPagePeeking = YES;
        [self.scrollView setZoomScale:1.0 animated:YES];
        [self updatePeekButtonAppearance];
    }
}

#pragma mark - Proportional Manual Crop Overlay (Odd / Even / Both)

- (void)presentManualCropOverlay {
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0 || self.cropOverlayView != nil) return;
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

    K93NormRect initialNorm = [self normalizedTopLeftRectForPDFCrop:self.renderedBaseCropRect
                                                       fullPageRect:fullRect];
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
        s.underlayImageView.image = nil;
        s.renderedBaseCropRect = CGRectZero;
        s.articleFlowStep = 0;
        [s renderCurrentPageResetZoom:YES];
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
        s.underlayImageView.image = nil;
        s.renderedBaseCropRect = CGRectZero;
        s.articleFlowStep = 0;
        [s renderCurrentPageResetZoom:YES];
    };
    overlay.onCancel = ^{
        [weakSelf dismissManualCropOverlay];
    };

    self.chrome.tapRecognizer.enabled = NO;
    self.cropOverlayView = overlay;
    [self.view addSubview:overlay];
    [self updatePeekButtonAppearance];
}

- (void)dismissManualCropOverlay {
    if (self.cropOverlayView) {
        [self.cropOverlayView removeFromSuperview];
        self.cropOverlayView = nil;
    }
    self.chrome.tapRecognizer.enabled = YES;
    [self updatePeekButtonAppearance];
}

#pragma mark - PDF Internal Hyperlink & Footnote Quick-Peek Popover (360x220pt Flat 1px)

- (nullable K93PDFLink *)pdfLinkAtPointInPageContainer:(CGPoint)pt {
    if (!self.pdfDoc || CGRectIsEmpty(self.renderedFullPageRect) || CGRectIsEmpty(self.renderedBaseCropRect)) {
        return nil;
    }
    CGSize containerSz = self.pageContainerView.bounds.size;
    if (containerSz.width <= 1.0 || containerSz.height <= 1.0) return nil;

    K93NormRect baseNorm = [self normalizedTopLeftRectForPDFCrop:self.renderedBaseCropRect
                                                    fullPageRect:self.renderedFullPageRect];
    NSArray<K93PDFLink *> *links = [self.pdfDoc linksForPage:self.currentPage];
    if (links.count == 0) return nil;

    CGFloat padPts = 10.0 / fmax(1.0, self.scrollView.zoomScale);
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
    CGPoint pt = [gr locationInView:self.pageContainerView];
    K93PDFLink *link = [self pdfLinkAtPointInPageContainer:pt];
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

    /* Compute a focused preview crop around the link destination anchor on targetPageIndex */
    CGFloat cropFracH = 0.34;
    CGFloat cropFracW = 0.94;
    CGFloat topNormY = link.hasTargetPoint ? fmax(0.0, fmin(1.0 - cropFracH, link.targetNormalizedPoint.y - 0.04)) : 0.0;
    CGFloat leftNormX = link.hasTargetPoint ? fmax(0.0, fmin(1.0 - cropFracW, link.targetNormalizedPoint.x - 0.04)) : 0.03;

    /* Convert top-left normalized preview window to bottom-left upright PDF coordinates */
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

    /* Flat 360x220pt 1px border popover (zero drop shadow, zero blur) */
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
    [jumpBtn setTitleColor:theme.libraryChipSelectedTextColor forState:UIControlStateNormal];
    jumpBtn.layer.cornerRadius = 6.0;
    [jumpBtn addTarget:self action:@selector(handleJumpToPendingLink) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:jumpBtn];

    self.linkPopoverBackdrop = backdrop;
    self.linkPopoverCard = card;
    [self.view addSubview:backdrop];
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
    [self goToPage:target recordBackStack:YES];
}

- (void)dismissLinkPopover {
    self.pendingPopoverLink = nil;
    if (self.linkPopoverBackdrop) {
        [self.linkPopoverBackdrop removeFromSuperview];
        self.linkPopoverBackdrop = nil;
        self.linkPopoverCard = nil;
    }
    [self updatePeekButtonAppearance];
}

#pragma mark - Zooming (CATiledLayer Vector 1.0x - 8.0x)

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    UIView *v = touch.view;
    if (self.linkPopoverBackdrop != nil && gestureRecognizer.view == self.linkPopoverBackdrop) {
        if ([v isDescendantOfView:self.linkPopoverCard]) {
            return NO;
        }
        return YES;
    }
    if (gestureRecognizer == self.doubleTapRecognizer || gestureRecognizer == self.linkTapRecognizer) {
        if ([self isSettingsCardPresented] || self.cropOverlayView != nil || self.linkPopoverBackdrop != nil) {
            return NO;
        }
        if ([v isKindOfClass:[UIControl class]] || [v isDescendantOfView:self.peekButton]) {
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

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer == self.linkTapRecognizer) {
        if (self.cropOverlayView != nil || self.linkPopoverBackdrop != nil || [self isSettingsCardPresented]) {
            return NO;
        }
        CGPoint pt = [gestureRecognizer locationInView:self.pageContainerView];
        return ([self pdfLinkAtPointInPageContainer:pt] != nil);
    }
    return YES;
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)gr {
    if ([self isSettingsCardPresented] || self.cropOverlayView != nil) return;
    [self dismissLinkPopover];
    [self.pdfDoc cancelPendingPreheat];
    self.isFullPagePeeking = NO;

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
    self.isFullPagePeeking = NO;
    [self.pdfDoc cancelPendingPreheat];
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    (void)scrollView;
    [self centerPageContainerView];
}

- (void)scrollViewDidEndZooming:(UIScrollView *)scrollView withView:(UIView *)view atScale:(CGFloat)scale {
    (void)scrollView;
    (void)view;
    [self centerPageContainerView];
    [self updatePeekButtonAppearance];
    if (scale <= 1.05 &&
        self.lastViewportSize.width >= 10.0 && self.lastViewportSize.height >= 10.0) {
        [self.pdfDoc preheatNeighborsForPage:self.currentPage
                                viewportSize:self.lastViewportSize
                                    cropMode:self.settings.pdfCropMode
                                 oddNormCrop:self.settings.oddCropRect
                                evenNormCrop:self.settings.evenCropRect
                               enhanceConfig:K93ScanEnhanceConfigFromSettings(self.settings)];
    }
}

#pragma mark - K93ReaderChromeDelegate

- (BOOL)readerChromeShouldHandleGestures:(K93ReaderChrome *)chrome {
    (void)chrome;
    /* Disable horizontal swipe page turns when zoomed > 1.05x, Zoom Lock enabled, or overlay open */
    if ([self isSettingsCardPresented] || self.cropOverlayView != nil || self.linkPopoverBackdrop != nil) {
        return NO;
    }
    if (self.settings.zoomLock || self.scrollView.zoomScale > 1.05) {
        return NO;
    }
    return YES;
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
        self.currentPage -= 1;
        self.articleFlowStep = (self.settings.articleFlow != K93ArticleFlowModeOff) ? -1 : 0;
        [self renderCurrentPageResetZoom:YES];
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
        self.currentPage += 1;
        self.articleFlowStep = 0;
        [self renderCurrentPageResetZoom:YES];
    } else {
        [self.chrome showToastMessage:@"Last page"];
    }
}

- (void)readerChrome:(K93ReaderChrome *)chrome didScrubToPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    [self goToPage:pageIndex recordBackStack:NO];
}

- (nullable NSString *)readerChrome:(K93ReaderChrome *)chrome previewSubtitleForPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    NSString *title = [self outlineTitleForPage:pageIndex];
    return title.length > 0 ? title : nil;
}

- (void)readerChromeDidRequestGoToPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.pdfDoc || self.pdfDoc.pageCount <= 0) return;
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [K93ReaderChrome goToPageAlertWithCurrentPage:self.currentPage
                                                                  totalPages:self.pdfDoc.pageCount
                                                                   onConfirm:^(NSInteger pageIndex) {
        [weakSelf goToPage:pageIndex recordBackStack:YES];
    }];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)readerChrome:(K93ReaderChrome *)chrome didSelectThemeMode:(K93ThemeMode)themeMode {
    (void)chrome;
    if (self.settings.themeMode == themeMode) return;
    self.settings.themeMode = themeMode;
    [[K93Database sharedDatabase] saveSettings:self.settings];
    [K93Theme setSavedGlobalThemeMode:themeMode];
    [self.pdfDoc cancelPendingPreheat];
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
        if (item.pageIndex >= 0) [weakSelf goToPage:item.pageIndex recordBackStack:YES];
    };
    tocVC.onSelectBookmark = ^(K93Bookmark *bm) {
        [weakSelf goToPage:bm.pageIndex recordBackStack:YES];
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
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        BOOL cropOrLayoutChanged = (strongSelf.settings.pdfCropMode != updated.pdfCropMode ||
                                    ![(strongSelf.settings.oddCrop ?: @"") isEqualToString:(updated.oddCrop ?: @"")] ||
                                    ![(strongSelf.settings.evenCrop ?: @"") isEqualToString:(updated.evenCrop ?: @"")] ||
                                    strongSelf.settings.articleFlow != updated.articleFlow ||
                                    strongSelf.settings.readingDirection != updated.readingDirection ||
                                    strongSelf.settings.showFooter != updated.showFooter);
        BOOL themeChanged = (strongSelf.settings.themeMode != updated.themeMode);
        BOOL scanChanged = !K93ScanEnhanceConfigEqual(K93ScanEnhanceConfigFromSettings(strongSelf.settings),
                                                      K93ScanEnhanceConfigFromSettings(updated));
        strongSelf.settings = updated;
        strongSelf.chrome.footerVisible = updated.showFooter;
        [[K93Database sharedDatabase] saveSettings:updated];
        if (themeChanged) {
            [K93Theme setSavedGlobalThemeMode:updated.themeMode];
        }
        if (cropOrLayoutChanged || themeChanged || scanChanged) {
            [strongSelf.pdfDoc invalidatePreheatCache];
        }
        if (cropOrLayoutChanged) {
            strongSelf.articleFlowStep = 0;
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
        if (!s || !s.pdfDoc || s.pdfDoc.pageCount <= 0) return;
        double pct = (double)(s.currentPage + 1) / (double)s.pdfDoc.pageCount;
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
        if (!s || !s.pdfDoc || s.pdfDoc.pageCount <= 0) return;
        [sync pullProgressForFileAtPath:s.book.filePath completion:^(K93KoSyncProgress * _Nullable remote, NSError * _Nullable err) {
            if (err || !remote) {
                [s.chrome showToastMessage:(err.localizedDescription ?: @"No remote progress")];
                return;
            }
            NSInteger target = (NSInteger)llround(remote.percentage * (double)(s.pdfDoc.pageCount - 1));
            [s goToPage:target recordBackStack:YES];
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
