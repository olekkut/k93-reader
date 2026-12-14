#import "K93TextReaderViewController.h"
#import "K93CoreTextPaginator.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93ReaderChrome.h"
#import "K93SettingsPanel.h"
#import "K93TOCBookmarksViewController.h"
#import "K93KoSyncClient.h"
#import "K93ModuleRegistry.h"
#import "K93DictionaryViewController.h"
#import <CoreText/CoreText.h>

static NSString * const kK93TextShowProgressBarKey = @"K93PrefShowProgressBar";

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

#pragma mark - Sleek Non-Blocking Loading Shimmer Card

@interface K93BookLoadingCardView : UIView
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) UILabel *formatBadgeLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIView *shimmerBar;
- (void)configureWithBook:(K93Book *)book;
- (void)applyTheme:(K93Theme *)theme;
- (void)setCoverImage:(nullable UIImage *)image;
- (void)showErrorMessage:(NSString *)message;
- (void)startShimmer;
- (void)stopShimmer;
@end

@implementation K93BookLoadingCardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;

        _cardView = [[UIView alloc] initWithFrame:CGRectZero];
        _cardView.layer.cornerRadius = 14.0;
        _cardView.layer.borderWidth = 0.75;
        _cardView.layer.shadowColor = [UIColor blackColor].CGColor;
        _cardView.layer.shadowOpacity = 0.14;
        _cardView.layer.shadowRadius = 16.0;
        _cardView.layer.shadowOffset = CGSizeMake(0.0, 6.0);
        [self addSubview:_cardView];

        _coverImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverImageView.contentMode = UIViewContentModeScaleAspectFill;
        _coverImageView.clipsToBounds = YES;
        _coverImageView.layer.cornerRadius = 5.0;
        _coverImageView.layer.borderWidth = 0.5;
        [_cardView addSubview:_coverImageView];

        _formatBadgeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatBadgeLabel.font = [UIFont boldSystemFontOfSize:11.0];
        _formatBadgeLabel.textAlignment = NSTextAlignmentCenter;
        [_coverImageView addSubview:_formatBadgeLabel];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_cardView addSubview:_titleLabel];

        _authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _authorLabel.font = [UIFont systemFontOfSize:12.5];
        _authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_cardView addSubview:_authorLabel];

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
        _spinner.hidesWhenStopped = YES;
        [_cardView addSubview:_spinner];

        _statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _statusLabel.font = [UIFont systemFontOfSize:12.0];
        _statusLabel.text = @"Opening book...";
        [_cardView addSubview:_statusLabel];

        _shimmerBar = [[UIView alloc] initWithFrame:CGRectZero];
        _shimmerBar.layer.cornerRadius = 2.0;
        [_cardView addSubview:_shimmerBar];
    }
    return self;
}

- (void)configureWithBook:(K93Book *)book {
    self.titleLabel.text = (book.title.length > 0) ? book.title : (book.fileName ?: @"Book");
    self.authorLabel.text = (book.author.length > 0) ? book.author : K93BookFormatBadgeTitle(book.format);
    self.formatBadgeLabel.text = K93BookFormatBadgeTitle(book.format);
    self.statusLabel.text = @"Opening book...";
}

- (void)setCoverImage:(nullable UIImage *)image {
    self.coverImageView.image = image;
    self.formatBadgeLabel.hidden = (image != nil);
}

- (void)showErrorMessage:(NSString *)message {
    [self stopShimmer];
    self.shimmerBar.hidden = YES;
    self.statusLabel.text = message ?: @"Unable to open book.";
    self.statusLabel.numberOfLines = 2;
}

- (void)applyTheme:(K93Theme *)theme {
    self.cardView.backgroundColor = theme.surfaceColor;
    self.cardView.layer.borderColor = theme.borderColor.CGColor;
    self.coverImageView.backgroundColor = theme.libraryChipBackgroundColor;
    self.coverImageView.layer.borderColor = theme.borderColor.CGColor;
    self.formatBadgeLabel.textColor = theme.secondaryTextColor;
    self.titleLabel.textColor = theme.textColor;
    self.authorLabel.textColor = theme.secondaryTextColor;
    self.statusLabel.textColor = theme.secondaryTextColor;
    self.spinner.activityIndicatorViewStyle = theme.isDark
        ? UIActivityIndicatorViewStyleWhite
        : UIActivityIndicatorViewStyleGray;
    self.shimmerBar.backgroundColor = [theme.accentColor colorWithAlphaComponent:0.45];
}

- (void)startShimmer {
    [self.spinner startAnimating];
    self.shimmerBar.hidden = NO;
    self.shimmerBar.alpha = 0.25;
    [UIView animateWithDuration:0.65
                          delay:0.0
                        options:(UIViewAnimationOptionRepeat | UIViewAnimationOptionAutoreverse | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        self.shimmerBar.alpha = 0.85;
    } completion:nil];
}

- (void)stopShimmer {
    [self.spinner stopAnimating];
    [self.shimmerBar.layer removeAllAnimations];
    self.shimmerBar.alpha = 0.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    CGFloat cardW = MIN(348.0, MAX(240.0, w - 48.0));
    CGFloat cardH = 120.0;
    self.cardView.frame = CGRectMake(floor((w - cardW) * 0.5), floor((h - cardH) * 0.48), cardW, cardH);
    self.cardView.layer.shadowPath =
        [UIBezierPath bezierPathWithRoundedRect:self.cardView.bounds cornerRadius:14.0].CGPath;

    CGFloat coverW = 58.0;
    CGFloat coverH = 88.0;
    self.coverImageView.frame = CGRectMake(16.0, 16.0, coverW, coverH);
    self.formatBadgeLabel.frame = self.coverImageView.bounds;

    CGFloat textX = CGRectGetMaxX(self.coverImageView.frame) + 14.0;
    CGFloat textW = MAX(100.0, cardW - textX - 16.0);
    self.titleLabel.frame = CGRectMake(textX, 16.0, textW, 38.0);
    self.authorLabel.frame = CGRectMake(textX, 56.0, textW, 18.0);
    self.spinner.frame = CGRectMake(textX, 82.0, 18.0, 18.0);
    CGFloat stX = self.spinner.isAnimating ? (textX + 24.0) : textX;
    self.statusLabel.frame = CGRectMake(stX, 80.0, MAX(60.0, cardW - stX - 16.0), 22.0);
    self.shimmerBar.frame = CGRectMake(textX, 106.0, textW, 3.0);
}

@end

#pragma mark - K93TextReaderViewController

@interface K93TextReaderViewController () <K93ReaderChromeDelegate>
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, strong) K93BookSettings *settings;
@property (nonatomic, strong, nullable) K93TextDocument *document;
@property (nonatomic, strong, nullable) K93CoreTextPaginator *paginator;
@property (nonatomic, strong) K93TextPageView *pageView;
@property (nonatomic, strong) K93BookLoadingCardView *loadingCard;
@property (nonatomic, strong) K93ReaderChrome *chrome;
@property (nonatomic, strong) UILongPressGestureRecognizer *wordLookupRecognizer;
@property (nonatomic, strong) NSArray<K93Highlight *> *bookHighlights;
@property (nonatomic, assign) NSInteger currentPageIndex;
@property (nonatomic, assign) NSInteger currentChapterIndex;
@property (nonatomic, assign) NSInteger anchorChapterCharOffset;
@property (nonatomic, assign) NSInteger anchorCharOffset;
@property (nonatomic, assign) CGSize lastViewportSize;
@property (nonatomic, assign) BOOL documentLoaded;
@property (nonatomic, assign) BOOL openStarted;
@property (nonatomic, assign) NSUInteger openGeneration;
@property (nonatomic, assign) NSUInteger reflowGeneration;
@end

@implementation K93TextReaderViewController

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _book = [book copy];
        _anchorCharOffset = MAX(0, book.charOffset);
        _currentPageIndex = MAX(0, book.currentPage);
        _currentChapterIndex = MAX(0, book.currentChapter);
        _anchorChapterCharOffset = 0;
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

    self.loadingCard = [[K93BookLoadingCardView alloc] initWithFrame:self.view.bounds];
    [self.loadingCard configureWithBook:self.book];
    [self.view addSubview:self.loadingCard];
    [self.loadingCard startShimmer];

    __weak typeof(self) weakSelf = self;
    [[K93LibraryManager sharedManager] coverImageForBook:self.book
                                              targetSize:CGSizeMake(116.0, 176.0)
                                              completion:^(UIImage *image) {
        __strong typeof(weakSelf) s = weakSelf;
        if (s && image) {
            [s.loadingCard setCoverImage:image];
        }
    }];

    self.chrome = [[K93ReaderChrome alloc] init];
    self.chrome.delegate = self;
    self.chrome.footerVisible = self.settings.showFooter;
    NSNumber *pbPref = [[NSUserDefaults standardUserDefaults] objectForKey:kK93TextShowProgressBarKey];
    self.chrome.showProgressBar = pbPref ? [pbPref boolValue] : YES;
    self.chrome.showHighlightButton = YES;
    self.chrome.showSearchButton = YES;
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    self.chrome.showDictionaryButton = [reg isModuleEnabled:K93ModuleIdDictionary];
    self.chrome.showSyncButton = [reg isModuleEnabled:K93ModuleIdKoSync];
    [self.chrome attachToView:self.view];
    [self.chrome setBookTitle:(self.book.title.length > 0 ? self.book.title : self.book.fileName)];

    self.wordLookupRecognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                              action:@selector(handleLongPressWordLookup:)];
    self.wordLookupRecognizer.minimumPressDuration = 0.45;
    [self.pageView addGestureRecognizer:self.wordLookupRecognizer];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleModuleRegistryChanged:)
                                                 name:K93ModuleRegistryDidChangeNotification
                                               object:nil];

    [self applyThemeColors];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self beginAsyncOpenIfNeeded];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self persistProgress];
    if (self.isMovingFromParentViewController) {
        self.openGeneration++;
        self.reflowGeneration++;
        [self.paginator cancelBackgroundPagination];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    self.openGeneration++;
    self.reflowGeneration++;
    [self.paginator cancelBackgroundPagination];
    [self.chrome detach];
    [self.paginator clearCaches];
}

- (void)handleModuleRegistryChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        self.chrome.showDictionaryButton = [reg isModuleEnabled:K93ModuleIdDictionary];
        self.chrome.showSyncButton = [reg isModuleEnabled:K93ModuleIdKoSync];
    });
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

- (CGRect)pageFrameForBounds:(CGRect)bounds {
    CGFloat footerH = self.settings.showFooter ? 24.0 : 0.0;
    return CGRectMake(0.0, 0.0, CGRectGetWidth(bounds), MAX(120.0, CGRectGetHeight(bounds) - footerH));
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGRect pageFrame = [self pageFrameForBounds:bounds];
    self.pageView.frame = pageFrame;
    self.loadingCard.frame = pageFrame;
    [self.chrome layoutInBounds:bounds];

    if (!self.openStarted && pageFrame.size.width >= 40.0 && pageFrame.size.height >= 40.0) {
        [self beginAsyncOpenIfNeeded];
    } else if (self.documentLoaded && !CGSizeEqualToSize(self.lastViewportSize, pageFrame.size)) {
        self.lastViewportSize = pageFrame.size;
        [self reflowPreservingPosition];
    }
}

- (void)applyThemeColors {
    K93Theme *theme = [K93Theme themeForMode:self.settings.themeMode];
    self.view.backgroundColor = theme.backgroundColor;
    self.pageView.pageBackgroundColor = theme.backgroundColor;
    self.pageView.backgroundColor = theme.backgroundColor;
    [self.loadingCard applyTheme:theme];
    [self.chrome applyTheme:theme];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (K93TextLayoutConfig *)buildLayoutConfigForViewport:(CGSize)viewportSize {
    K93TextLayoutConfig *cfg = [K93TextLayoutConfig configFromSettings:self.settings viewportSize:viewportSize];
    [[K93Theme themeForMode:self.settings.themeMode] applyToTextLayoutConfig:cfg];
    return cfg;
}

#pragma mark - Zero-Lag Async Chapter-First Open & Lazy Reflow

- (void)beginAsyncOpenIfNeeded {
    if (self.openStarted) return;
    CGRect pageFrame = [self pageFrameForBounds:self.view.bounds];
    CGSize vp = pageFrame.size;
    if (vp.width < 40.0 || vp.height < 40.0) return;

    self.openStarted = YES;
    self.lastViewportSize = vp;
    NSUInteger gen = ++self.openGeneration;
    NSInteger targetChapter = MAX(0, self.book.currentChapter);
    K93TextLayoutConfig *cfg = [self buildLayoutConfigForViewport:vp];

    __weak typeof(self) weakSelf = self;
    [K93CoreTextPaginator openBookAsync:self.book
                               database:[K93Database sharedDatabase]
                                 config:cfg
                          targetChapter:targetChapter
                             readyBlock:^(K93CoreTextPaginator *paginator, NSError *error) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.openGeneration != gen) {
            [paginator cancelBackgroundPagination];
            return;
        }
        if (error || !paginator || paginator.totalPageCount <= 0) {
            [s.loadingCard showErrorMessage:(error.localizedDescription ?: @"Unable to parse document.")];
            return;
        }

        s.paginator = paginator;
        s.document = paginator.document;
        s.pageView.paginator = paginator;
        s.documentLoaded = YES;

        if (s.document.title.length > 0) {
            [s.chrome setBookTitle:s.document.title];
        }

        /* Restore saved position in targetChapter immediately without blocking. */
        NSInteger initialPage = 0;
        if (s.anchorCharOffset > 0) {
            NSInteger candidate = [paginator globalPageIndexForGlobalCharOffset:s.anchorCharOffset];
            K93PageSlice *candSlice = (candidate >= 0) ? [paginator pageSliceAtIndex:candidate] : nil;
            if (candSlice && (targetChapter == 0 || candSlice.chapterIndex == targetChapter)) {
                initialPage = candidate;
            } else if (targetChapter > 0) {
                initialPage = [paginator firstGlobalPageIndexForChapter:targetChapter];
            }
        } else if (targetChapter > 0) {
            initialPage = [paginator firstGlobalPageIndexForChapter:targetChapter];
        } else if (s.book.currentPage > 0 && s.book.currentPage < paginator.totalPageCount) {
            initialPage = s.book.currentPage;
        }

        if (initialPage < 0) initialPage = 0;
        if (initialPage >= paginator.totalPageCount) {
            initialPage = paginator.totalPageCount - 1;
        }
        s.currentPageIndex = initialPage;

        [s.loadingCard stopShimmer];
        [UIView animateWithDuration:0.18 animations:^{
            s.loadingCard.alpha = 0.0;
        } completion:^(BOOL finished) {
            (void)finished;
            s.loadingCard.hidden = YES;
        }];

        [s refreshCurrentPageDisplay];

        /* If viewport rotated while opening asynchronously, trigger clean reflow now. */
        CGRect currentPF = [s pageFrameForBounds:s.view.bounds];
        if (!CGSizeEqualToSize(s.lastViewportSize, currentPF.size) &&
            currentPF.size.width >= 40.0 && currentPF.size.height >= 40.0) {
            s.lastViewportSize = currentPF.size;
            [s reflowPreservingPosition];
        }
    } progressBlock:^(NSInteger totalPageCount, NSInteger paginatedChapters, NSInteger totalChapters, BOOL finished) {
        (void)paginatedChapters;
        (void)totalChapters;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.openGeneration != gen || !s.paginator) return;
        [s handleBackgroundPaginationProgressWithTotalPages:totalPageCount finished:finished];
    }];
}

- (void)handleBackgroundPaginationProgressWithTotalPages:(NSInteger)totalPageCount finished:(BOOL)finished {
    if (!self.paginator || totalPageCount <= 0) return;

    /* Preserve exact visible page inside currentChapter without jumping as earlier chapters paginate. */
    NSInteger remapped = [self.paginator globalPageIndexForChapter:self.currentChapterIndex
                                               charOffsetInChapter:self.anchorChapterCharOffset];
    if (remapped >= 0 && remapped < totalPageCount) {
        self.currentPageIndex = remapped;
        self.pageView.pageIndex = remapped;
        self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:remapped];
    }

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    [self.chrome updatePageIndex:self.currentPageIndex
                      totalPages:MAX(1, totalPageCount)
                   isApproximate:!finished
                    chapterTitle:slice.chapterTitle];

    if (finished) {
        [self persistProgress];
    }
}

- (void)reflowPreservingPosition {
    if (!self.paginator) return;
    CGSize vp = self.pageView.bounds.size;
    if (vp.width < 40.0 || vp.height < 40.0) return;

    if (self.paginator.totalPageCount > 0) {
        K93PageSlice *curSlice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
        if (curSlice) {
            self.currentChapterIndex = MAX(0, curSlice.chapterIndex);
            self.anchorChapterCharOffset = (NSInteger)curSlice.attributedRange.location;
        }
        self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:self.currentPageIndex];
    }

    NSUInteger rGen = ++self.reflowGeneration;
    [self.paginator cancelBackgroundPagination];

    K93TextLayoutConfig *cfg = [self buildLayoutConfigForViewport:vp];
    NSInteger targetChap = MAX(0, self.currentChapterIndex);

    __weak typeof(self) weakSelf = self;
    [self.paginator paginateConfig:cfg
                     targetChapter:targetChap
                startBackgroundAll:YES
                     progressBlock:^(NSInteger totalPageCount, NSInteger paginatedChapters, NSInteger totalChapters, BOOL finished) {
        (void)paginatedChapters;
        (void)totalChapters;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.reflowGeneration != rGen || !s.paginator) return;
        [s handleBackgroundPaginationProgressWithTotalPages:totalPageCount finished:finished];
    }];

    NSInteger restored = [self.paginator globalPageIndexForChapter:targetChap
                                               charOffsetInChapter:self.anchorChapterCharOffset];
    if (restored < 0) {
        restored = [self.paginator globalPageIndexForGlobalCharOffset:self.anchorCharOffset];
    }
    if (restored < 0) restored = 0;
    if (self.paginator.totalPageCount > 0 && restored >= self.paginator.totalPageCount) {
        restored = self.paginator.totalPageCount - 1;
    }
    self.currentPageIndex = restored;
    [self refreshCurrentPageDisplay];
}

- (void)applyInstantThemeSwitch:(K93ThemeMode)themeMode {
    self.settings.themeMode = themeMode;
    [K93Theme setSavedGlobalThemeMode:themeMode];
    [[K93Database sharedDatabase] saveSettings:self.settings];
    [self applyThemeColors];

    if (self.paginator && self.documentLoaded) {
        CGSize vp = self.pageView.bounds.size;
        if (vp.width >= 40.0 && vp.height >= 40.0) {
            K93TextLayoutConfig *cfg = [self buildLayoutConfigForViewport:vp];
            [self.paginator updateThemeConfig:cfg];
            [self.pageView setNeedsDisplay];
        }
    }
}

- (void)refreshCurrentPageDisplay {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    self.currentPageIndex = MAX(0, MIN(self.currentPageIndex, self.paginator.totalPageCount - 1));
    self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:self.currentPageIndex];

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    if (slice) {
        self.currentChapterIndex = MAX(0, slice.chapterIndex);
        self.anchorChapterCharOffset = (NSInteger)slice.attributedRange.location;
    }

    self.pageView.pageIndex = self.currentPageIndex;
    self.pageView.highlights = self.bookHighlights;
    [self.pageView setNeedsDisplay];

    [self.chrome updatePageIndex:self.currentPageIndex
                      totalPages:self.paginator.totalPageCount
                   isApproximate:!self.paginator.isPaginationComplete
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
                                           currentChapter:(slice ? slice.chapterIndex : self.currentChapterIndex)
                                               charOffset:self.anchorCharOffset
                                                 progress:progress];
}

- (void)goToPageIndex:(NSInteger)pageIndex {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    NSInteger clamped = MAX(0, MIN(pageIndex, self.paginator.totalPageCount - 1));
    self.currentPageIndex = clamped;
    [self refreshCurrentPageDisplay];
}

#pragma mark - Navigation Drawer Helper (TOC / Bookmarks / Highlights / Search)

- (void)presentNavigationDrawerAtSegment:(NSInteger)segmentIndex {
    K93Database *db = [K93Database sharedDatabase];
    K93TOCBookmarksViewController *tocVC =
        [[K93TOCBookmarksViewController alloc] initWithTOCItems:(self.document.tableOfContents ?: @[])
                                                      bookmarks:[db bookmarksForBookId:self.book.bookId]
                                                     highlights:[db highlightsForBookId:self.book.bookId]
                                                  searchEnabled:YES];
    tocVC.theme = [K93Theme themeForMode:self.settings.themeMode];
    tocVC.initialSegmentIndex = segmentIndex;
    tocVC.currentChapterIndex = self.currentChapterIndex;
    tocVC.currentPageIndex = self.currentPageIndex;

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

- (nullable NSString *)readerChrome:(K93ReaderChrome *)chrome previewSubtitleForPageIndex:(NSInteger)pageIndex {
    (void)chrome;
    if (!self.paginator || pageIndex < 0 || pageIndex >= self.paginator.totalPageCount) return nil;
    K93PageSlice *slice = [self.paginator pageSliceAtIndex:pageIndex];
    return slice.chapterTitle;
}

- (void)readerChrome:(K93ReaderChrome *)chrome didSelectThemeMode:(K93ThemeMode)themeMode {
    (void)chrome;
    [self applyInstantThemeSwitch:themeMode];
}

- (void)readerChromeDidRequestGoToPage:(K93ReaderChrome *)chrome {
    (void)chrome;
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert =
        [K93ReaderChrome goToPageAlertWithCurrentPage:self.currentPageIndex
                                           totalPages:self.paginator.totalPageCount
                                            onConfirm:^(NSInteger pageIndex) {
            [weakSelf goToPageIndex:pageIndex];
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
    self.openGeneration++;
    self.reflowGeneration++;
    [self.paginator cancelBackgroundPagination];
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
    [self presentNavigationDrawerAtSegment:0];
}

- (void)readerChromeDidTapSearch:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self presentNavigationDrawerAtSegment:3];
}

- (nullable NSString *)wordAtPageViewPoint:(CGPoint)point {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return nil;
    K93TextLayoutConfig *cfg = self.paginator.layoutConfig;
    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    if (!cfg || !slice) return nil;

    NSAttributedString *chapterAttr = [self.paginator attributedStringForChapter:slice.chapterIndex];
    if (!chapterAttr || slice.attributedRange.location >= chapterAttr.length) return nil;

    NSUInteger clampedLen = MIN(slice.attributedRange.length, chapterAttr.length - slice.attributedRange.location);
    if (clampedLen == 0) return nil;
    NSAttributedString *pageAttr = [chapterAttr attributedSubstringFromRange:NSMakeRange(slice.attributedRange.location, clampedLen)];

    CGRect bounds = self.pageView.bounds;
    CGFloat cw = fmax(120.0, bounds.size.width - cfg.marginHorizontal * 2.0);
    CGFloat ch = fmax(120.0, bounds.size.height - cfg.marginVertical * 2.0);
    CGFloat cx = (bounds.size.width - cw) * 0.5;
    CGFloat cy = (bounds.size.height - ch) * 0.5;
    CGRect contentRect = CGRectMake(cx, cy, cw, ch);

    CGRect ctRect = CGRectMake(contentRect.origin.x,
                               bounds.size.height - CGRectGetMaxY(contentRect),
                               contentRect.size.width,
                               contentRect.size.height);

    CGPathRef path = CGPathCreateWithRect(ctRect, NULL);
    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)pageAttr);
    CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, NULL);

    CFArrayRef lines = CTFrameGetLines(frame);
    CFIndex lineCount = CFArrayGetCount(lines);
    CGPoint *origins = (lineCount > 0) ? (CGPoint *)malloc((size_t)lineCount * sizeof(CGPoint)) : NULL;
    NSString *matchedWord = nil;

    if (origins != NULL) {
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), origins);
        CGFloat ctTapY = bounds.size.height - point.y;
        CGFloat relX = point.x - ctRect.origin.x;
        CGFloat relY = ctTapY - ctRect.origin.y;

        CFIndex bestLine = -1;
        CGFloat bestDist = 28.0;
        for (CFIndex i = 0; i < lineCount; i++) {
            CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, i);
            CGFloat ascent = 0.0, descent = 0.0, leading = 0.0;
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
            CGFloat lineY = origins[i].y;
            if (relY >= lineY - descent - 6.0 && relY <= lineY + ascent + 6.0) {
                bestLine = i;
                break;
            }
            CGFloat mid = lineY + (ascent - descent) * 0.5;
            CGFloat dist = fabs(relY - mid);
            if (dist < bestDist) {
                bestDist = dist;
                bestLine = i;
            }
        }

        if (bestLine >= 0) {
            CTLineRef line = (CTLineRef)CFArrayGetValueAtIndex(lines, bestLine);
            CGPoint localPt = CGPointMake(relX - origins[bestLine].x, 0.0);
            CFIndex charIdx = CTLineGetStringIndexForPosition(line, localPt);
            NSString *raw = pageAttr.string;
            if (charIdx != kCFNotFound && raw.length > 0) {
                NSUInteger idx = (NSUInteger)MAX(0, MIN((NSInteger)raw.length - 1, (NSInteger)charIdx));
                NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
                if (![letters characterIsMember:[raw characterAtIndex:idx]] && idx > 0) {
                    if ([letters characterIsMember:[raw characterAtIndex:idx - 1]]) {
                        idx--;
                    }
                }
                if ([letters characterIsMember:[raw characterAtIndex:idx]]) {
                    NSUInteger start = idx;
                    while (start > 0) {
                        unichar c = [raw characterAtIndex:start - 1];
                        if ([letters characterIsMember:c] || c == '\'' || c == '-') {
                            start--;
                        } else {
                            break;
                        }
                    }
                    NSUInteger end = idx + 1;
                    while (end < raw.length) {
                        unichar c = [raw characterAtIndex:end];
                        if ([letters characterIsMember:c] || c == '\'' || c == '-') {
                            end++;
                        } else {
                            break;
                        }
                    }
                    NSString *candidate = [raw substringWithRange:NSMakeRange(start, end - start)];
                    NSCharacterSet *trim = [NSCharacterSet characterSetWithCharactersInString:@"'-"];
                    candidate = [candidate stringByTrimmingCharactersInSet:trim];
                    if (candidate.length >= 2) {
                        matchedWord = candidate;
                    }
                }
            }
        }
        free(origins);
    }

    CFRelease(frame);
    CFRelease(framesetter);
    CGPathRelease(path);
    return matchedWord;
}

- (void)presentDictionaryLookupForWord:(nullable NSString *)word {
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdDictionary]) {
        [self.chrome showToastMessage:@"Dictionary module is disabled"];
        return;
    }
    [K93DictionaryViewController presentFromViewController:self
                                               initialWord:word
                                                 themeMode:self.settings.themeMode];
}

- (void)handleLongPressWordLookup:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdDictionary]) return;
    if (self.chrome.isHUDVisible) return;

    CGPoint pt = [gr locationInView:self.pageView];
    NSString *word = [self wordAtPageViewPoint:pt];
    [self presentDictionaryLookupForWord:word];
}

- (void)readerChromeDidTapDictionary:(K93ReaderChrome *)chrome {
    (void)chrome;
    [self presentDictionaryLookupForWord:nil];
}

- (void)readerChromeDidTapSettings:(K93ReaderChrome *)chrome {
    (void)chrome;
    K93SettingsPanel *panel = [[K93SettingsPanel alloc] initWithSettings:self.settings
                                                                    mode:K93SettingsPanelModeText];
    panel.showProgressBar = self.chrome.showProgressBar;
    __weak typeof(self) weakSelf = self;
    panel.onProgressBarChanged = ^(BOOL showProgressBar) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.chrome.showProgressBar = showProgressBar;
        [[NSUserDefaults standardUserDefaults] setBool:showProgressBar forKey:kK93TextShowProgressBarKey];
    };
    panel.onSettingsChanged = ^(K93BookSettings *updated) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;

        BOOL needsReflow = (![s.settings.fontFamily isEqualToString:updated.fontFamily] ||
                            fabs(s.settings.fontSize - updated.fontSize) > 0.01 ||
                            fabs(s.settings.lineHeight - updated.lineHeight) > 0.005 ||
                            fabs(s.settings.marginHorizontal - updated.marginHorizontal) > 0.5 ||
                            fabs(s.settings.marginVertical - updated.marginVertical) > 0.5 ||
                            s.settings.textAlignment != updated.textAlignment ||
                            s.settings.showFooter != updated.showFooter);
        BOOL themeChanged = (s.settings.themeMode != updated.themeMode);

        s.settings = updated;
        s.chrome.footerVisible = updated.showFooter;
        [[K93Database sharedDatabase] saveSettings:updated];

        if (themeChanged) {
            [s applyThemeColors];
        }
        if (needsReflow) {
            [s.view setNeedsLayout];
            [s.view layoutIfNeeded];
            s.lastViewportSize = s.pageView.bounds.size;
            [s reflowPreservingPosition];
        } else if (themeChanged && s.paginator && s.documentLoaded) {
            K93TextLayoutConfig *cfg = [s buildLayoutConfigForViewport:s.pageView.bounds.size];
            [s.paginator updateThemeConfig:cfg];
            [s.pageView setNeedsDisplay];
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
    sheet.popoverPresentationController.sourceRect = self.chrome.syncButton
        ? self.chrome.syncButton.frame
        : CGRectMake(CGRectGetWidth(self.view.bounds) - 104.0, 44.0, 44.0, 20.0);
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
