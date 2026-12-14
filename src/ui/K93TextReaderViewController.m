#import "K93TextReaderViewController.h"
#import "K93CoreTextPaginator.h"
#import "K93FontManager.h"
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

static NSString * const kK93TextShowProgressBarKey   = @"K93PrefShowProgressBar";
static NSString * const kK93TextFooterDisplayModeKey = @"K93PrefFooterDisplayMode";
static NSString * const kK93GlobalFontFamilyKey      = @"K93GlobalTextFontFamily";
static NSString * const kK93GlobalFontSizeKey        = @"K93GlobalTextFontSize";
static NSString * const kK93GlobalLineHeightKey      = @"K93GlobalTextLineHeight";
static NSString * const kK93GlobalMarginHKey         = @"K93GlobalTextMarginH";
static NSString * const kK93GlobalMarginVKey         = @"K93GlobalTextMarginV";
static NSString * const kK93GlobalAlignmentKey       = @"K93GlobalTextAlignment";
static NSString * const kK93GlobalColumnModeKey      = @"K93GlobalTextColumnMode";
static NSString * const kK93GlobalShowFooterKey      = @"K93GlobalTextShowFooter";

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
        _cardView.layer.cornerRadius = 4.0;
        _cardView.layer.borderWidth = 1.0;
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

- (K93BookSettings *)loadEffectiveSettingsForBookId:(int64_t)bookId {
    K93Database *db = [K93Database sharedDatabase];
    if (bookId > 0 && [db hasSavedSettingsForBookId:bookId]) {
        K93BookSettings *perBook = [db settingsForBookId:bookId];
        if (perBook) {
            perBook.rememberPerBook = YES;
            return perBook;
        }
    }

    K93BookSettings *s = [K93BookSettings defaultSettingsForBookId:bookId];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    s.themeMode = [K93Theme savedGlobalThemeMode];
    NSString *savedFont = [ud stringForKey:kK93GlobalFontFamilyKey];
    if (savedFont.length > 0) {
        s.fontFamily = [K93FontManager normalizedFontFamily:savedFont];
    } else {
        s.fontFamily = [K93FontManager defaultFontFamily];
    }
    if ([ud objectForKey:kK93GlobalFontSizeKey]) {
        CGFloat fs = (CGFloat)[ud doubleForKey:kK93GlobalFontSizeKey];
        if (fs >= 12.0 && fs <= 34.0) s.fontSize = fs;
    }
    if ([ud objectForKey:kK93GlobalLineHeightKey]) {
        CGFloat lh = (CGFloat)[ud doubleForKey:kK93GlobalLineHeightKey];
        if (lh >= 1.1 && lh <= 1.8) s.lineHeight = lh;
    }
    if ([ud objectForKey:kK93GlobalMarginHKey]) {
        CGFloat mh = (CGFloat)[ud doubleForKey:kK93GlobalMarginHKey];
        if (mh >= 16.0 && mh <= 120.0) s.marginHorizontal = mh;
    }
    if ([ud objectForKey:kK93GlobalMarginVKey]) {
        CGFloat mv = (CGFloat)[ud doubleForKey:kK93GlobalMarginVKey];
        if (mv >= 16.0 && mv <= 100.0) s.marginVertical = mv;
    }
    if ([ud objectForKey:kK93GlobalAlignmentKey]) {
        NSInteger al = [ud integerForKey:kK93GlobalAlignmentKey];
        s.textAlignment = (al == K93TextAlignmentJustified) ? K93TextAlignmentJustified : K93TextAlignmentLeft;
    }
    if ([ud objectForKey:kK93GlobalColumnModeKey]) {
        NSInteger cm = [ud integerForKey:kK93GlobalColumnModeKey];
        if (cm >= K93ColumnModeAuto && cm <= K93ColumnModeTwo) {
            s.columnMode = (K93ColumnMode)cm;
        }
    }
    if ([ud objectForKey:kK93GlobalShowFooterKey]) {
        s.showFooter = [ud boolForKey:kK93GlobalShowFooterKey];
    }
    s.rememberPerBook = NO;
    return s;
}

- (void)saveGlobalTextSettings:(K93BookSettings *)settings {
    if (!settings) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [K93Theme setSavedGlobalThemeMode:settings.themeMode];
    [ud setObject:([K93FontManager normalizedFontFamily:settings.fontFamily]) forKey:kK93GlobalFontFamilyKey];
    [ud setDouble:(double)settings.fontSize forKey:kK93GlobalFontSizeKey];
    [ud setDouble:(double)settings.lineHeight forKey:kK93GlobalLineHeightKey];
    [ud setDouble:(double)settings.marginHorizontal forKey:kK93GlobalMarginHKey];
    [ud setDouble:(double)settings.marginVertical forKey:kK93GlobalMarginVKey];
    [ud setInteger:(NSInteger)settings.textAlignment forKey:kK93GlobalAlignmentKey];
    [ud setInteger:(NSInteger)settings.columnMode forKey:kK93GlobalColumnModeKey];
    [ud setBool:settings.showFooter forKey:kK93GlobalShowFooterKey];
}

- (void)persistCurrentSettings:(K93BookSettings *)settings {
    if (!settings) return;
    K93Database *db = [K93Database sharedDatabase];
    if (settings.rememberPerBook) {
        [db saveSettings:settings];
    } else {
        [self saveGlobalTextSettings:settings];
        if (self.book.bookId > 0) {
            [db deleteSettingsForBookId:self.book.bookId];
        }
    }
}

- (void)updateChromeColumnGeometryAndTicks {
    CGRect pageBounds = self.pageView.bounds;
    if (pageBounds.size.width >= 40.0 && pageBounds.size.height >= 40.0) {
        CGFloat colInset = 0.0;
        CGFloat colWidth = 0.0;
        if (self.paginator) {
            [self.paginator textColumnHorizontalSpanForBounds:pageBounds outInset:&colInset outWidth:&colWidth];
            [self.chrome setFooterColumnHorizontalInset:colInset width:colWidth];
            [self.chrome setChapterTickPositions:[self.paginator levelOneChapterTickFractions]];
        } else {
            K93TextLayoutConfig *cfg = [self buildLayoutConfigForViewport:pageBounds.size];
            if ([cfg resolvedColumnCount] == 2 && pageBounds.size.width > pageBounds.size.height) {
                [self.chrome setFooterColumnHorizontalInset:56.0 width:MAX(120.0, pageBounds.size.width - 112.0)];
            } else {
                CGFloat w = MAX(120.0, floor(pageBounds.size.width - cfg.marginHorizontal * 2.0));
                CGFloat inset = floor((pageBounds.size.width - w) * 0.5);
                [self.chrome setFooterColumnHorizontalInset:inset width:w];
            }
        }
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.settings = [self loadEffectiveSettingsForBookId:self.book.bookId];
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
    NSNumber *fmPref = [[NSUserDefaults standardUserDefaults] objectForKey:kK93TextFooterDisplayModeKey];
    if (fmPref != nil) {
        NSInteger rawMode = [fmPref integerValue];
        if (rawMode >= K93FooterDisplayModeFull && rawMode <= K93FooterDisplayModeHidden) {
            self.chrome.footerDisplayMode = (K93FooterDisplayMode)rawMode;
        }
    }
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
    [self updateChromeColumnGeometryAndTicks];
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
    [self updateChromeColumnGeometryAndTicks];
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
            NSInteger sStart = (NSInteger)curSlice.attributedRange.location;
            NSInteger sEnd = sStart + (NSInteger)curSlice.attributedRange.length;
            BOOL anchorInsideSlice = (curSlice.chapterIndex == self.currentChapterIndex &&
                                      self.anchorChapterCharOffset >= sStart &&
                                      self.anchorChapterCharOffset < sEnd);
            if (!anchorInsideSlice) {
                self.currentChapterIndex = MAX(0, curSlice.chapterIndex);
                self.anchorChapterCharOffset = sStart;
            }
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
    [self refreshCurrentPageDisplayPreservingAnchor:YES];
}

- (void)applyInstantThemeSwitch:(K93ThemeMode)themeMode {
    self.settings.themeMode = themeMode;
    [K93Theme setSavedGlobalThemeMode:themeMode];
    [self persistCurrentSettings:self.settings];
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
    [self refreshCurrentPageDisplayPreservingAnchor:NO];
}

- (void)refreshCurrentPageDisplayPreservingAnchor:(BOOL)preserveAnchor {
    if (!self.paginator || self.paginator.totalPageCount <= 0) return;
    self.currentPageIndex = MAX(0, MIN(self.currentPageIndex, self.paginator.totalPageCount - 1));
    self.anchorCharOffset = [self.paginator globalCharOffsetForPageIndex:self.currentPageIndex];

    K93PageSlice *slice = [self.paginator pageSliceAtIndex:self.currentPageIndex];
    if (slice) {
        NSInteger sStart = (NSInteger)slice.attributedRange.location;
        NSInteger sEnd = sStart + (NSInteger)slice.attributedRange.length;
        BOOL keepExisting = (preserveAnchor &&
                             slice.chapterIndex == self.currentChapterIndex &&
                             self.anchorChapterCharOffset >= sStart &&
                             self.anchorChapterCharOffset < sEnd);
        if (!keepExisting) {
            self.currentChapterIndex = MAX(0, slice.chapterIndex);
            self.anchorChapterCharOffset = sStart;
        }
    }

    self.pageView.pageIndex = self.currentPageIndex;
    self.pageView.highlights = self.bookHighlights;
    [self.pageView setNeedsDisplay];

    [self updateChromeColumnGeometryAndTicks];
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

- (void)readerChrome:(K93ReaderChrome *)chrome didChangeFooterDisplayMode:(K93FooterDisplayMode)mode {
    (void)chrome;
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)mode forKey:kK93TextFooterDisplayModeKey];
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
        K93Theme *activeTheme = [K93Theme themeForMode:s.settings.themeMode];
        hl.colorHex = activeTheme.highlightColorHexes.firstObject ?: @"#F5E18C";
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
    return [self.paginator wordAtPoint:point
                         inPageAtIndex:self.currentPageIndex
                                bounds:self.pageView.bounds];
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
    panel.rememberPerBook = self.settings.rememberPerBook;
    __weak typeof(self) weakSelf = self;
    panel.onProgressBarChanged = ^(BOOL showProgressBar) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.chrome.showProgressBar = showProgressBar;
        [[NSUserDefaults standardUserDefaults] setBool:showProgressBar forKey:kK93TextShowProgressBarKey];
    };
    panel.onRememberPerBookChanged = ^(BOOL rememberPerBook) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.settings.rememberPerBook = rememberPerBook;
        [s persistCurrentSettings:s.settings];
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
                            s.settings.columnMode != updated.columnMode ||
                            s.settings.showFooter != updated.showFooter);
        BOOL themeChanged = (s.settings.themeMode != updated.themeMode);

        s.settings = updated;
        s.chrome.footerVisible = updated.showFooter;
        [s persistCurrentSettings:updated];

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
    [panel presentAsPopoverFromViewController:self
                                   sourceView:self.view
                                   sourceRect:[self.chrome settingsButtonRectInHostView]];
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
    sheet.popoverPresentationController.backgroundColor = [K93Theme themeForMode:self.settings.themeMode].elevatedColor;
    sheet.popoverPresentationController.sourceView = self.chrome.topBar;
    sheet.popoverPresentationController.sourceRect = self.chrome.syncButton
        ? self.chrome.syncButton.frame
        : CGRectMake(CGRectGetWidth(self.view.bounds) - 104.0, 44.0, 44.0, 20.0);
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
