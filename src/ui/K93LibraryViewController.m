#import "K93LibraryViewController.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93BookCoverGenerator.h"
#import "K93BookDetailsViewController.h"
#import "K93DiagnosticsViewController.h"
#import "K93ModulesViewController.h"
#import "K93ModuleRegistry.h"
#import "K93MemoryCoordinator.h"
#import "K93WiFiTransferViewController.h"
#import "K93PDFReaderViewController.h"
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
#import "K93DjVuReaderViewController.h"
#endif
#import "K93TextReaderViewController.h"
#import "K93CBZReaderViewController.h"
#import "K93AudioPlayerViewController.h"
#import "K93WiFiServer.h"
#import "K93OPDSViewController.h"
#import "K93KoSyncClient.h"
#import "K93HTTPClient.h"

#import <math.h>

typedef NS_ENUM(NSInteger, K93BrowseScope) {
    K93BrowseScopeBooks       = 0,
    K93BrowseScopeSeries      = 1,
    K93BrowseScopeAuthors     = 2,
    K93BrowseScopeCollections = 3
};

typedef NS_ENUM(NSInteger, K93StatusFilter) {
    K93StatusFilterAll      = 0,
    K93StatusFilterReading  = 1,
    K93StatusFilterUnread   = 2,
    K93StatusFilterFinished = 3
};

typedef NS_ENUM(NSInteger, K93ShelfEntryKind) {
    K93ShelfEntryKindBook       = 0,
    K93ShelfEntryKindSeries     = 1,
    K93ShelfEntryKindAuthor     = 2,
    K93ShelfEntryKindCollection = 3,
    K93ShelfEntryKindFolder     = 4
};

@interface K93ShelfEntry : NSObject
@property (nonatomic, assign) K93ShelfEntryKind kind;
@property (nonatomic, strong, nullable) K93Book *leadBook;
@property (nonatomic, copy) NSArray<K93Book *> *books;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *badgeText;
@property (nonatomic, assign) double progress;
@property (nonatomic, assign) int64_t collectionId;
@property (nonatomic, copy) NSString *folderRelPath;
@end

@implementation K93ShelfEntry
- (instancetype)init {
    self = [super init];
    if (self) {
        _books = @[];
        _title = @"";
        _subtitle = @"";
        _badgeText = @"";
        _folderRelPath = @"";
    }
    return self;
}
@end

static NSString *k93_titleForMediaScope(K93MediaScope scope) {
    switch (scope) {
        case K93MediaScopeAll:       return @"All";
        case K93MediaScopeBooks:     return @"Books";
        case K93MediaScopeDocuments: return @"Documents";
        case K93MediaScopeComics:    return @"Comics";
        case K93MediaScopeAudio:     return @"Audio";
    }
    return @"All";
}

static BOOL k93_isMediaScopeEnabledInRegistry(K93MediaScope scope, K93ModuleRegistry *reg) {
    switch (scope) {
        case K93MediaScopeAll:
            return YES;
        case K93MediaScopeBooks:
            return ([reg isModuleEnabled:K93ModuleIdEPUB] ||
                    [reg isModuleEnabled:K93ModuleIdFB2] ||
                    [reg isModuleEnabled:K93ModuleIdMOBI] ||
                    [reg isModuleEnabled:K93ModuleIdRTF] ||
                    [reg isModuleEnabled:K93ModuleIdHTML] ||
                    [reg isModuleEnabled:K93ModuleIdDOCX] ||
                    [reg isModuleEnabled:K93ModuleIdMarkdownTxt]);
        case K93MediaScopeDocuments:
            return ([reg isModuleEnabled:K93ModuleIdPDF] ||
                    [reg isModuleEnabled:K93ModuleIdDjVu]);
        case K93MediaScopeComics:
            return [reg isModuleEnabled:K93ModuleIdCBZ];
        case K93MediaScopeAudio:
            return [reg isModuleEnabled:K93ModuleIdAudiobook];
    }
    return YES;
}

static NSArray<NSNumber *> *k93_enabledMediaScopes(K93ModuleRegistry *reg) {
    NSArray<NSNumber *> *all = @[
        @(K93MediaScopeAll),
        @(K93MediaScopeBooks),
        @(K93MediaScopeDocuments),
        @(K93MediaScopeComics),
        @(K93MediaScopeAudio)
    ];
    NSMutableArray<NSNumber *> *enabled = [NSMutableArray arrayWithCapacity:all.count];
    for (NSNumber *n in all) {
        if (k93_isMediaScopeEnabledInRegistry((K93MediaScope)n.integerValue, reg)) {
            [enabled addObject:n];
        }
    }
    return enabled;
}

static BOOL k93_bookMatchesStatusFilter(K93Book *book, K93StatusFilter statusFilter) {
    if (!book) return NO;
    switch (statusFilter) {
        case K93StatusFilterAll:      return YES;
        case K93StatusFilterReading:  return (book.readingStatus == K93ReadingStatusReading);
        case K93StatusFilterUnread:   return (book.readingStatus == K93ReadingStatusUnread);
        case K93StatusFilterFinished: return (book.readingStatus == K93ReadingStatusFinished);
    }
    return YES;
}

static NSString *k93_titleForStatusFilter(K93StatusFilter filter) {
    switch (filter) {
        case K93StatusFilterAll:      return @"All";
        case K93StatusFilterReading:  return @"Reading";
        case K93StatusFilterUnread:   return @"Unread";
        case K93StatusFilterFinished: return @"Finished";
    }
    return @"All";
}

static NSString *k93_statusLabelForReadingStatus(K93ReadingStatus st) {
    switch (st) {
        case K93ReadingStatusReading:  return @"Reading";
        case K93ReadingStatusFinished: return @"Finished";
        case K93ReadingStatusUnread:
        default:                       return @"Unread";
    }
}

static K93SortOrder k93_sortOrderForSegmentIndex(NSInteger idx) {
    switch (idx) {
        case 0: return K93SortOrderRecent;
        case 1: return K93SortOrderTitle;
        case 2: return K93SortOrderAuthor;
        case 3: return K93SortOrderSize;
        default: return K93SortOrderRecent;
    }
}

static NSString *k93_formatFileSize(int64_t bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
}

static NSString *k93_progressSummaryForBook(K93Book *book) {
    if (!book) return @"";
    NSInteger pct = (NSInteger)llround(MAX(0.0, MIN(1.0, book.progress)) * 100.0);
    if (K93BookFormatIsAudiobook(book.format)) {
        if (book.durationSeconds > 1.0 && (book.lastPositionSeconds > 0.5 || book.progress > 0.0 || book.lastOpened > 0.0)) {
            return [NSString stringWithFormat:@"%ld%% - %@ / %@",
                    (long)pct,
                    K93FormatDurationSeconds(book.lastPositionSeconds),
                    K93FormatDurationSeconds(book.durationSeconds)];
        }
        if (book.durationSeconds > 1.0) {
            return [NSString stringWithFormat:@"New - %@", K93FormatDurationSeconds(book.durationSeconds)];
        }
        if (book.progress > 0.0) {
            return [NSString stringWithFormat:@"%ld%% listened", (long)pct];
        }
        if (book.lastOpened > 0.0) {
            return @"Opened - 0:00";
        }
        return [NSString stringWithFormat:@"New - %@", k93_formatFileSize(book.fileSize)];
    }

    if (book.totalPages > 0 && (book.lastOpened > 0.0 || book.progress > 0.0 || book.currentPage > 0)) {
        NSInteger dispPage = MIN(book.totalPages, MAX(1, book.currentPage + 1));
        if (book.currentChapter > 0 && book.format != K93BookFormatPDF && book.format != K93BookFormatDjVu && book.format != K93BookFormatCBZ) {
            return [NSString stringWithFormat:@"%ld%% - Ch. %ld - Page %ld / %ld",
                    (long)pct, (long)(book.currentChapter + 1), (long)dispPage, (long)book.totalPages];
        }
        return [NSString stringWithFormat:@"%ld%% - Page %ld of %ld",
                (long)pct, (long)dispPage, (long)book.totalPages];
    }
    if (book.progress > 0.0) {
        if (book.currentChapter > 0) {
            return [NSString stringWithFormat:@"%ld%% - Chapter %ld",
                    (long)pct, (long)(book.currentChapter + 1)];
        }
        return [NSString stringWithFormat:@"%ld%% read", (long)pct];
    }
    if (book.lastOpened > 0.0) {
        return @"Opened - Page 1";
    }
    return [NSString stringWithFormat:@"New - %@", k93_formatFileSize(book.fileSize)];
}

static NSArray<K93Book *> *k93_sortSeriesVolumes(NSArray<K93Book *> *books) {
    return [books sortedArrayUsingComparator:^NSComparisonResult(K93Book *a, K93Book *b) {
        BOOL aHas = (a.seriesIndex > 0.0);
        BOOL bHas = (b.seriesIndex > 0.0);
        if (aHas && bHas && fabs(a.seriesIndex - b.seriesIndex) > 0.0001) {
            return (a.seriesIndex < b.seriesIndex) ? NSOrderedAscending : NSOrderedDescending;
        }
        if (aHas != bHas) {
            return aHas ? NSOrderedAscending : NSOrderedDescending;
        }
        return [(a.title ?: @"") localizedCaseInsensitiveCompare:(b.title ?: @"")];
    }];
}

#pragma mark - Lightweight CoreGraphics Template Nav Icons

static UIImage *k93_gridOrListIcon(BOOL showGridIcon) {
    CGSize sz = CGSizeMake(20.0, 20.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    [[UIColor blackColor] setFill];
    if (showGridIcon) {
        CGFloat s = 7.0;
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(2.0, 2.0, s, s) cornerRadius:1.5] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(11.0, 2.0, s, s) cornerRadius:1.5] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(2.0, 11.0, s, s) cornerRadius:1.5] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(11.0, 11.0, s, s) cornerRadius:1.5] fill];
    } else {
        for (NSInteger i = 0; i < 3; i++) {
            CGFloat y = 3.5 + i * 5.5;
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(2.0, y, 3.0, 2.5) cornerRadius:1.0] fill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(7.0, y, 11.0, 2.5) cornerRadius:1.0] fill];
        }
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_infoCircleIcon(void) {
    CGSize sz = CGSizeMake(20.0, 20.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    [[UIColor blackColor] setStroke];
    [[UIColor blackColor] setFill];
    UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(1.5, 1.5, 17.0, 17.0)];
    circle.lineWidth = 1.5;
    [circle stroke];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(9.0, 5.2, 2.0, 2.0)] fill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(9.1, 8.8, 1.8, 6.2) cornerRadius:0.9] fill];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_themeModeIcon(BOOL isDark) {
    CGSize sz = CGSizeMake(20.0, 20.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    [[UIColor blackColor] setStroke];
    [[UIColor blackColor] setFill];
    if (isDark) {
        UIBezierPath *sun = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(6.0, 6.0, 8.0, 8.0)];
        sun.lineWidth = 1.5;
        [sun stroke];
        for (NSInteger i = 0; i < 8; i++) {
            CGFloat angle = (CGFloat)i * (CGFloat)M_PI / 4.0f;
            CGFloat cx = 10.0, cy = 10.0;
            UIBezierPath *ray = [UIBezierPath bezierPath];
            [ray moveToPoint:CGPointMake(cx + cosf((float)angle) * 6.2f, cy + sinf((float)angle) * 6.2f)];
            [ray addLineToPoint:CGPointMake(cx + cosf((float)angle) * 8.6f, cy + sinf((float)angle) * 8.6f)];
            ray.lineWidth = 1.4;
            ray.lineCapStyle = kCGLineCapRound;
            [ray stroke];
        }
    } else {
        UIBezierPath *moon = [UIBezierPath bezierPath];
        [moon addArcWithCenter:CGPointMake(10.5, 10.0) radius:7.2 startAngle:0.75 endAngle:(CGFloat)(M_PI * 2.0 - 1.15) clockwise:YES];
        [moon addArcWithCenter:CGPointMake(13.8, 8.6) radius:5.8 startAngle:(CGFloat)(M_PI * 1.48) endAngle:(CGFloat)(M_PI * 0.62) clockwise:NO];
        [moon closePath];
        moon.lineWidth = 1.4;
        [moon stroke];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_miniPlayPauseIcon(BOOL isPlaying) {
    CGSize sz = CGSizeMake(20.0, 20.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    [[UIColor blackColor] setFill];
    if (isPlaying) {
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(4.0, 3.0, 4.0, 14.0) cornerRadius:1.0] fill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(12.0, 3.0, 4.0, 14.0) cornerRadius:1.0] fill];
    } else {
        UIBezierPath *tri = [UIBezierPath bezierPath];
        [tri moveToPoint:CGPointMake(5.0, 3.0)];
        [tri addLineToPoint:CGPointMake(17.0, 10.0)];
        [tri addLineToPoint:CGPointMake(5.0, 17.0)];
        [tri closePath];
        [tri fill];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_miniCloseIcon(void) {
    CGSize sz = CGSizeMake(18.0, 18.0);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    [[UIColor blackColor] setStroke];
    UIBezierPath *xPath = [UIBezierPath bezierPath];
    xPath.lineWidth = 1.8;
    xPath.lineCapStyle = kCGLineCapRound;
    [xPath moveToPoint:CGPointMake(4.0, 4.0)];
    [xPath addLineToPoint:CGPointMake(14.0, 14.0)];
    [xPath moveToPoint:CGPointMake(14.0, 4.0)];
    [xPath addLineToPoint:CGPointMake(4.0, 14.0)];
    [xPath stroke];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

#pragma mark - 56pt Persistent Bottom Audiobook Mini-Bar (ZERO Blur)

static const CGFloat kK93AudioMiniBarHeight = 56.0;
static const CGFloat kK93ContinueStripHeight = 92.0;

@interface K93AudioMiniBarView : UIView
@property (nonatomic, strong) UIView *topHairline;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UIControl *bodyControl;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIButton *skipBackButton;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, copy, nullable) void (^onBodyTapped)(void);
@property (nonatomic, copy, nullable) void (^onSkipBackTapped)(void);
@property (nonatomic, copy, nullable) void (^onPlayPauseTapped)(void);
@property (nonatomic, copy, nullable) void (^onCloseTapped)(void);
- (void)applyTheme:(K93Theme *)theme;
- (void)configureWithSession:(K93AudiobookSession *)session;
@end

@implementation K93AudioMiniBarView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;
        self.opaque = YES;

        _topHairline = [[UIView alloc] initWithFrame:CGRectZero];
        _topHairline.opaque = YES;
        [self addSubview:_topHairline];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.opaque = YES;
        [self addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.opaque = YES;
        [_progressTrack addSubview:_progressFill];

        _bodyControl = [[UIControl alloc] initWithFrame:CGRectZero];
        [_bodyControl addTarget:self action:@selector(handleBodyTap) forControlEvents:UIControlEventTouchUpInside];
        _bodyControl.accessibilityLabel = @"Open Audiobook Player";
        [self addSubview:_bodyControl];

        _coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES;
        _coverView.opaque = YES;
        _coverView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        _coverView.userInteractionEnabled = NO;
        [_bodyControl addSubview:_coverView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.userInteractionEnabled = NO;
        _titleLabel.opaque = YES;
        [_bodyControl addSubview:_titleLabel];

        _metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _metaLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:11.5] ?: [UIFont systemFontOfSize:11.5];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.userInteractionEnabled = NO;
        _metaLabel.opaque = YES;
        [_bodyControl addSubview:_metaLabel];

        _skipBackButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_skipBackButton setTitle:@"-15s" forState:UIControlStateNormal];
        _skipBackButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
        _skipBackButton.accessibilityLabel = @"Skip back 15 seconds";
        [_skipBackButton addTarget:self action:@selector(handleSkipBackTap) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_skipBackButton];

        _playPauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _playPauseButton.accessibilityLabel = @"Play or Pause";
        [_playPauseButton addTarget:self action:@selector(handlePlayPauseTap) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_playPauseButton];

        _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_closeButton setImage:k93_miniCloseIcon() forState:UIControlStateNormal];
        _closeButton.accessibilityLabel = @"Close Audiobook Player";
        [_closeButton addTarget:self action:@selector(handleCloseTap) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_closeButton];
    }
    return self;
}

- (void)handleBodyTap { if (self.onBodyTapped) self.onBodyTapped(); }
- (void)handleSkipBackTap { if (self.onSkipBackTapped) self.onSkipBackTapped(); }
- (void)handlePlayPauseTap { if (self.onPlayPauseTapped) self.onPlayPauseTapped(); }
- (void)handleCloseTap { if (self.onCloseTapped) self.onCloseTapped(); }

- (void)applyTheme:(K93Theme *)theme {
    UIColor *bg = theme.elevatedColor;
    self.backgroundColor = bg;
    self.bodyControl.backgroundColor = bg;
    self.topHairline.backgroundColor = theme.hairlineColor;
    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;
    self.coverView.layer.borderColor = theme.hairlineColor.CGColor;
    self.coverView.backgroundColor = theme.canvasColor;
    self.titleLabel.backgroundColor = bg;
    self.titleLabel.textColor = theme.inkColor;
    self.metaLabel.backgroundColor = bg;
    self.metaLabel.textColor = theme.mutedColor;
    [self.skipBackButton setTitleColor:theme.inkColor forState:UIControlStateNormal];
    self.playPauseButton.tintColor = theme.accentColor;
    self.closeButton.tintColor = theme.mutedColor;
}

- (void)configureWithSession:(K93AudiobookSession *)session {
    if (!session || !session.hasActiveBook) return;
    K93Book *book = session.book;
    self.coverView.image = session.coverImage;
    self.titleLabel.text = book.title.length > 0 ? book.title : (book.fileName ?: @"Audiobook");

    double remChap = [session currentChapterRemainingSeconds];
    NSString *remStr = K93FormatDurationSeconds(remChap);
    NSString *speedStr = [NSString stringWithFormat:@"%.2gx", session.playbackRate];
    if (session.isSleepFading) {
        self.metaLabel.text = [NSString stringWithFormat:@"-%@ left   %@   Fading", remStr, speedStr];
    } else {
        self.metaLabel.text = [NSString stringWithFormat:@"-%@ left   %@", remStr, speedStr];
    }

    [self.playPauseButton setImage:k93_miniPlayPauseIcon(session.isPlaying) forState:UIControlStateNormal];
    self.playPauseButton.accessibilityLabel = session.isPlaying ? @"Pause" : @"Play";

    double dur = session.durationSeconds;
    self.progressValue = (dur > 0.0) ? fmax(0.0, fmin(1.0, session.currentSeconds / dur)) : 0.0;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    if (w < 40.0 || h < 20.0) return;

    CGFloat hairline = 1.0 / [UIScreen mainScreen].scale;
    self.topHairline.frame = CGRectMake(0.0, 0.0, w, hairline);

    CGFloat progH = 2.0;
    self.progressTrack.frame = CGRectMake(0.0, h - progH, w, progH);
    self.progressFill.frame = CGRectMake(0.0, 0.0, floor(w * (CGFloat)self.progressValue), progH);

    CGFloat btnY = floor((h - 44.0) * 0.5);
    CGFloat closeW = 44.0;
    CGFloat playW  = 44.0;
    CGFloat skipW  = 48.0;
    CGFloat rightPad = 8.0;
    CGFloat gap = 4.0;

    CGFloat closeX = w - rightPad - closeW;
    CGFloat playX  = closeX - gap - playW;
    CGFloat skipX  = playX - gap - skipW;

    self.closeButton.frame     = CGRectMake(closeX, btnY, closeW, 44.0);
    self.playPauseButton.frame = CGRectMake(playX, btnY, playW, 44.0);
    self.skipBackButton.frame  = CGRectMake(skipX, btnY, skipW, 44.0);

    CGFloat bodyW = MAX(80.0, skipX - 8.0);
    self.bodyControl.frame = CGRectMake(0.0, hairline, bodyW, h - hairline - progH);

    CGFloat coverSize = 36.0;
    CGFloat coverX = 12.0;
    CGFloat coverY = floor((CGRectGetHeight(self.bodyControl.bounds) - coverSize) * 0.5);
    self.coverView.frame = CGRectMake(coverX, coverY, coverSize, coverSize);

    CGFloat textX = coverX + coverSize + 10.0;
    CGFloat textW = MAX(40.0, bodyW - textX - 6.0);
    self.titleLabel.frame = CGRectMake(textX, 9.0, textW, 19.0);
    self.metaLabel.frame  = CGRectMake(textX, 29.0, textW, 16.0);
}

@end

#pragma mark - Compact 92pt Continue Reading Strip (65% Active + 35% Quick-Switch Recents)

@interface K93ContinueReadingView : UIView
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIControl *primaryControl;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) UILabel *eyebrowLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *progressInfoLabel;
@property (nonatomic, strong) UIButton *resumeButton;

@property (nonatomic, strong) UIView *recentsDivider;
@property (nonatomic, strong) UILabel *recentsCaptionLabel;
@property (nonatomic, strong) UIControl *recentControl1;
@property (nonatomic, strong) UIImageView *recentCover1;
@property (nonatomic, strong) UIControl *recentControl2;
@property (nonatomic, strong) UIImageView *recentCover2;

@property (nonatomic, assign) double progressValue;
@property (nonatomic, assign) NSInteger recentCount;
@property (nonatomic, copy, nullable) NSString *representedPath;
@property (nonatomic, copy, nullable) NSString *recentPath1;
@property (nonatomic, copy, nullable) NSString *recentPath2;
@property (nonatomic, copy, nullable) void (^onResumeTapped)(void);
@property (nonatomic, copy, nullable) void (^onRecentTapped)(NSInteger index);
- (void)configureWithPrimaryBook:(K93Book *)book
                     recentBooks:(NSArray<K93Book *> *)recents
                           theme:(K93Theme *)theme;
@end

@implementation K93ContinueReadingView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;

        _cardView = [[UIView alloc] initWithFrame:CGRectZero];
        _cardView.opaque = YES;
        _cardView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        [self addSubview:_cardView];

        _primaryControl = [[UIControl alloc] initWithFrame:CGRectZero];
        _primaryControl.opaque = YES;
        [_primaryControl addTarget:self action:@selector(handleResumeTap) forControlEvents:UIControlEventTouchUpInside];
        [_cardView addSubview:_primaryControl];

        _coverImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverImageView.contentMode = UIViewContentModeScaleAspectFill;
        _coverImageView.clipsToBounds = YES; /* 0px cornerRadius = hardware scissor rect */
        _coverImageView.opaque = YES;
        _coverImageView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        _coverImageView.userInteractionEnabled = NO;
        [_primaryControl addSubview:_coverImageView];

        _eyebrowLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _eyebrowLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:10.0] ?: [UIFont boldSystemFontOfSize:10.0];
        _eyebrowLabel.opaque = YES;
        _eyebrowLabel.userInteractionEnabled = NO;
        [_primaryControl addSubview:_eyebrowLabel];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"Georgia-Bold" size:15.0] ?: [UIFont boldSystemFontOfSize:15.0];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        _titleLabel.userInteractionEnabled = NO;
        [_primaryControl addSubview:_titleLabel];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.opaque = YES;
        _progressTrack.userInteractionEnabled = NO;
        [_primaryControl addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.opaque = YES;
        _progressFill.userInteractionEnabled = NO;
        [_progressTrack addSubview:_progressFill];

        _progressInfoLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _progressInfoLabel.font = [UIFont systemFontOfSize:11.0];
        _progressInfoLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _progressInfoLabel.opaque = YES;
        _progressInfoLabel.userInteractionEnabled = NO;
        [_primaryControl addSubview:_progressInfoLabel];

        _resumeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _resumeButton.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
        [_resumeButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _resumeButton.layer.cornerRadius = 4.0; /* clipsToBounds=NO => no offscreen pass */
        _resumeButton.clipsToBounds = NO;
        [_resumeButton addTarget:self action:@selector(handleResumeTap) forControlEvents:UIControlEventTouchUpInside];
        [_cardView addSubview:_resumeButton];

        _recentsDivider = [[UIView alloc] initWithFrame:CGRectZero];
        _recentsDivider.opaque = YES;
        [_cardView addSubview:_recentsDivider];

        _recentsCaptionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _recentsCaptionLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:10.0] ?: [UIFont boldSystemFontOfSize:10.0];
        _recentsCaptionLabel.text = @"RECENT";
        _recentsCaptionLabel.opaque = YES;
        [_cardView addSubview:_recentsCaptionLabel];

        _recentControl1 = [[UIControl alloc] initWithFrame:CGRectZero];
        _recentControl1.opaque = YES;
        [_recentControl1 addTarget:self action:@selector(handleRecent1Tap) forControlEvents:UIControlEventTouchUpInside];
        [_cardView addSubview:_recentControl1];

        _recentCover1 = [[UIImageView alloc] initWithFrame:CGRectZero];
        _recentCover1.contentMode = UIViewContentModeScaleAspectFill;
        _recentCover1.clipsToBounds = YES;
        _recentCover1.opaque = YES;
        _recentCover1.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        _recentCover1.userInteractionEnabled = NO;
        [_recentControl1 addSubview:_recentCover1];

        _recentControl2 = [[UIControl alloc] initWithFrame:CGRectZero];
        _recentControl2.opaque = YES;
        [_recentControl2 addTarget:self action:@selector(handleRecent2Tap) forControlEvents:UIControlEventTouchUpInside];
        [_cardView addSubview:_recentControl2];

        _recentCover2 = [[UIImageView alloc] initWithFrame:CGRectZero];
        _recentCover2.contentMode = UIViewContentModeScaleAspectFill;
        _recentCover2.clipsToBounds = YES;
        _recentCover2.opaque = YES;
        _recentCover2.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        _recentCover2.userInteractionEnabled = NO;
        [_recentControl2 addSubview:_recentCover2];
    }
    return self;
}

- (void)handleResumeTap { if (self.onResumeTapped) self.onResumeTapped(); }
- (void)handleRecent1Tap { if (self.onRecentTapped) self.onRecentTapped(0); }
- (void)handleRecent2Tap { if (self.onRecentTapped) self.onRecentTapped(1); }

- (void)configureWithPrimaryBook:(K93Book *)book
                     recentBooks:(NSArray<K93Book *> *)recents
                           theme:(K93Theme *)theme {
    if (!book || !theme) return;
    self.representedPath = book.filePath;
    self.progressValue = MAX(0.0, MIN(1.0, book.progress));
    self.recentCount = (NSInteger)MIN((NSUInteger)2, recents.count);
    self.recentPath1 = (recents.count > 0) ? recents[0].filePath : @"";
    self.recentPath2 = (recents.count > 1) ? recents[1].filePath : @"";

    UIColor *cardBg = theme.libraryCardColor;
    self.backgroundColor = theme.libraryBackgroundColor;
    self.cardView.backgroundColor = cardBg;
    self.cardView.layer.borderColor = theme.borderColor.CGColor;
    self.primaryControl.backgroundColor = cardBg;

    self.coverImageView.layer.borderColor = theme.borderColor.CGColor;
    self.coverImageView.backgroundColor = theme.libraryChipBackgroundColor;
    self.eyebrowLabel.backgroundColor = cardBg;
    self.titleLabel.backgroundColor = cardBg;
    self.progressInfoLabel.backgroundColor = cardBg;

    BOOL isAudio = K93BookFormatIsAudiobook(book.format);
    BOOL hasStarted = (book.lastOpened > 0.0 || book.progress > 0.0 || book.lastPositionSeconds > 0.5);
    if (isAudio) {
        self.eyebrowLabel.text = hasStarted ? @"CONTINUE LISTENING" : @"READY TO LISTEN";
    } else {
        self.eyebrowLabel.text = hasStarted ? @"CONTINUE READING" : @"READY TO READ";
    }
    self.eyebrowLabel.textColor = theme.accentColor;

    self.titleLabel.text = book.title.length > 0 ? book.title : book.fileName;
    self.titleLabel.textColor = theme.textColor;

    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;
    self.progressInfoLabel.text = k93_progressSummaryForBook(book);
    self.progressInfoLabel.textColor = theme.secondaryTextColor;

    self.resumeButton.backgroundColor = theme.accentColor;
    if (isAudio) {
        [self.resumeButton setTitle:(hasStarted ? @"Listen" : @"Play") forState:UIControlStateNormal];
    } else {
        [self.resumeButton setTitle:(hasStarted ? @"Resume" : @"Read") forState:UIControlStateNormal];
    }

    self.recentsDivider.backgroundColor = theme.borderColor;
    self.recentsCaptionLabel.backgroundColor = cardBg;
    self.recentsCaptionLabel.textColor = theme.secondaryTextColor;
    self.recentControl1.backgroundColor = cardBg;
    self.recentCover1.layer.borderColor = theme.borderColor.CGColor;
    self.recentCover1.backgroundColor = theme.libraryChipBackgroundColor;
    self.recentControl2.backgroundColor = cardBg;
    self.recentCover2.layer.borderColor = theme.borderColor.CGColor;
    self.recentCover2.backgroundColor = theme.libraryChipBackgroundColor;

    if (recents.count > 0) {
        self.recentControl1.accessibilityLabel = recents[0].title ?: @"Recent book 1";
    }
    if (recents.count > 1) {
        self.recentControl2.accessibilityLabel = recents[1].title ?: @"Recent book 2";
    }

    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    if (w < 40.0 || h < 40.0) return;

    CGFloat sideInset = 16.0;
    CGFloat topPad = 6.0;
    CGFloat cardH = MAX(72.0, h - topPad * 2.0);
    CGRect cardRect = CGRectMake(sideInset, topPad, w - sideInset * 2.0, cardH);
    self.cardView.frame = cardRect;

    CGFloat cw = CGRectGetWidth(cardRect);
    CGFloat ch = CGRectGetHeight(cardRect);
    CGFloat hairline = 1.0 / [UIScreen mainScreen].scale;

    BOOL showRecents = (self.recentCount > 0 && cw >= 460.0);
    CGFloat leftW = showRecents ? floor(cw * 0.65) : cw;

    /* Left 65%: 52x78pt cover, title, progress bar, Resume button */
    CGFloat coverH = MIN(78.0, ch - 2.0);
    CGFloat coverW = floor(coverH * (52.0 / 78.0));
    CGFloat coverY = floor((ch - coverH) * 0.5);
    CGFloat btnW = (leftW >= 420.0) ? 84.0 : 72.0;
    CGFloat btnH = 32.0;
    CGFloat btnX = leftW - btnW - 12.0;

    self.primaryControl.frame = CGRectMake(0.0, 0.0, MAX(120.0, btnX - 8.0), ch);
    self.coverImageView.frame = CGRectMake(8.0, coverY, coverW, coverH);
    self.resumeButton.frame = CGRectMake(btnX, floor((ch - btnH) * 0.5), btnW, btnH);

    CGFloat textX = CGRectGetMaxX(self.coverImageView.frame) + 12.0;
    CGFloat textW = MAX(60.0, CGRectGetWidth(self.primaryControl.bounds) - textX - 4.0);
    self.eyebrowLabel.frame = CGRectMake(textX, 8.0, textW, 13.0);
    self.titleLabel.frame = CGRectMake(textX, 23.0, textW, 20.0);

    CGFloat barY = ch - 28.0;
    self.progressTrack.frame = CGRectMake(textX, barY, textW, 3.0);
    CGFloat fillW = (self.progressValue > 0.0) ? MAX(3.0, floor(textW * (CGFloat)self.progressValue)) : 0.0;
    self.progressFill.frame = CGRectMake(0.0, 0.0, MIN(textW, fillW), 3.0);
    self.progressInfoLabel.frame = CGRectMake(textX, barY + 6.0, textW, 15.0);

    /* Right 35%: up to 2 quick-switch 48x72pt recent covers */
    self.recentsDivider.hidden = !showRecents;
    self.recentsCaptionLabel.hidden = !showRecents;
    self.recentControl1.hidden = !showRecents;
    self.recentControl2.hidden = !(showRecents && self.recentCount > 1);

    if (showRecents) {
        self.recentsDivider.frame = CGRectMake(leftW, 8.0, hairline, ch - 16.0);
        CGFloat rightX = leftW + 12.0;
        CGFloat rightW = cw - rightX - 10.0;
        CGFloat rCoverH = MIN(72.0, ch - 8.0);
        CGFloat rCoverW = floor(rCoverH * (48.0 / 72.0));
        CGFloat rCoverY = floor((ch - rCoverH) * 0.5);

        BOOL fitsLabel = (rightW >= (rCoverW * 2.0 + 70.0));
        self.recentsCaptionLabel.hidden = !fitsLabel;
        CGFloat coversStartX = rightX;
        if (fitsLabel) {
            self.recentsCaptionLabel.frame = CGRectMake(rightX, floor((ch - 14.0) * 0.5), 54.0, 14.0);
            coversStartX = rightX + 58.0;
        }

        self.recentControl1.frame = CGRectMake(coversStartX, rCoverY, rCoverW, rCoverH);
        self.recentCover1.frame = self.recentControl1.bounds;

        if (self.recentCount > 1) {
            CGFloat c2X = coversStartX + rCoverW + 10.0;
            if (c2X + rCoverW <= cw - 8.0) {
                self.recentControl2.hidden = NO;
                self.recentControl2.frame = CGRectMake(c2X, rCoverY, rCoverW, rCoverH);
                self.recentCover2.frame = self.recentControl2.bounds;
            } else {
                self.recentControl2.hidden = YES;
            }
        }
    }
}

@end

@interface K93ContinueReadingHeaderView : UICollectionReusableView
@property (nonatomic, strong) K93ContinueReadingView *heroView;
@end

@implementation K93ContinueReadingHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        _heroView = [[K93ContinueReadingView alloc] initWithFrame:self.bounds];
        _heroView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_heroView];
    }
    return self;
}

@end

#pragma mark - 2:3 Grid Card Cell (Flat 1px Stacked Series Edges, Zero Drop Shadows)

@interface K93BookGridCell : UICollectionViewCell
@property (nonatomic, strong) UIView *stackEdgeTop;
@property (nonatomic, strong) UIView *stackEdgeMid;
@property (nonatomic, strong) UIView *coverFrameView;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *percentLabel;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, assign) BOOL isSeriesStack;
@property (nonatomic, copy) NSString *representedPath;
- (void)applyTheme:(K93Theme *)theme;
@end

@implementation K93BookGridCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        self.contentView.opaque = YES;
        CGFloat hairline = 1.0 / [UIScreen mainScreen].scale;

        /* Two crisp 1px flat stacked offset edges above series covers (0 drop shadows) */
        _stackEdgeTop = [[UIView alloc] initWithFrame:CGRectZero];
        _stackEdgeTop.opaque = YES;
        _stackEdgeTop.layer.borderWidth = hairline;
        _stackEdgeTop.hidden = YES;
        [self.contentView addSubview:_stackEdgeTop];

        _stackEdgeMid = [[UIView alloc] initWithFrame:CGRectZero];
        _stackEdgeMid.opaque = YES;
        _stackEdgeMid.layer.borderWidth = hairline;
        _stackEdgeMid.hidden = YES;
        [self.contentView addSubview:_stackEdgeMid];

        _coverFrameView = [[UIView alloc] initWithFrame:CGRectZero];
        _coverFrameView.opaque = YES;
        [self.contentView addSubview:_coverFrameView];

        _coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES; /* 0px cornerRadius = pure hardware scissor rect */
        _coverView.opaque = YES;
        _coverView.layer.borderWidth = hairline;
        [_coverFrameView addSubview:_coverView];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont boldSystemFontOfSize:9.5];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.opaque = YES;
        [self.contentView addSubview:_formatPill];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0] ?: [UIFont boldSystemFontOfSize:13.0];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        [self.contentView addSubview:_titleLabel];

        _authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _authorLabel.font = [UIFont systemFontOfSize:11.5];
        _authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _authorLabel.opaque = YES;
        [self.contentView addSubview:_authorLabel];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.opaque = YES;
        [self.contentView addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.opaque = YES;
        [_progressTrack addSubview:_progressFill];

        _percentLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _percentLabel.font = [UIFont systemFontOfSize:10.0];
        _percentLabel.textAlignment = NSTextAlignmentRight;
        _percentLabel.opaque = YES;
        [self.contentView addSubview:_percentLabel];
    }
    return self;
}

- (void)applyTheme:(K93Theme *)theme {
    UIColor *bg = theme.libraryBackgroundColor;
    self.backgroundColor = bg;
    self.contentView.backgroundColor = bg;
    self.stackEdgeTop.backgroundColor = theme.libraryChipBackgroundColor;
    self.stackEdgeTop.layer.borderColor = theme.borderColor.CGColor;
    self.stackEdgeMid.backgroundColor = theme.libraryCardColor;
    self.stackEdgeMid.layer.borderColor = theme.borderColor.CGColor;
    self.coverFrameView.backgroundColor = bg;
    self.coverView.layer.borderColor = theme.borderColor.CGColor;
    self.coverView.backgroundColor = theme.libraryCardColor;
    self.titleLabel.backgroundColor = bg;
    self.titleLabel.textColor = theme.textColor;
    self.authorLabel.backgroundColor = bg;
    self.authorLabel.textColor = theme.secondaryTextColor;
    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;
    self.percentLabel.backgroundColor = bg;
    self.percentLabel.textColor = theme.secondaryTextColor;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.representedPath = @"";
    self.progressValue = 0.0;
    self.isSeriesStack = NO;
    self.stackEdgeTop.hidden = YES;
    self.stackEdgeMid.hidden = YES;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);
    CGFloat coverH = floor(w * 1.5); /* Exact 2:3 book cover proportions */
    if (coverH > h - 56.0) {
        coverH = MAX(60.0, h - 56.0);
    }

    if (self.isSeriesStack) {
        self.stackEdgeTop.hidden = NO;
        self.stackEdgeMid.hidden = NO;
        self.stackEdgeTop.frame = CGRectMake(12.0, 0.0, MAX(20.0, w - 24.0), 5.0);
        self.stackEdgeMid.frame = CGRectMake(6.0, 4.0, MAX(20.0, w - 12.0), 5.0);
        self.coverFrameView.frame = CGRectMake(0.0, 8.0, w, coverH - 8.0);
    } else {
        self.stackEdgeTop.hidden = YES;
        self.stackEdgeMid.hidden = YES;
        self.coverFrameView.frame = CGRectMake(0.0, 0.0, w, coverH);
    }
    self.coverView.frame = self.coverFrameView.bounds;

    CGFloat pillW = self.isSeriesStack ? 50.0 : 40.0;
    CGFloat pillY = self.isSeriesStack ? 14.0 : 6.0;
    self.formatPill.frame = CGRectMake(w - pillW - 6.0, pillY, pillW, 17.0);

    CGFloat metaY = coverH + 7.0;
    self.titleLabel.frame = CGRectMake(0.0, metaY, w, 32.0);
    self.authorLabel.frame = CGRectMake(0.0, metaY + 33.0, w, 15.0);

    CGFloat barY = h - 8.0;
    BOOL showPct = (self.progressValue > 0.005);
    self.percentLabel.hidden = !showPct;
    CGFloat pctW = showPct ? 30.0 : 0.0;
    CGFloat barW = MAX(20.0, w - pctW - (showPct ? 6.0 : 0.0));
    self.progressTrack.frame = CGRectMake(0.0, barY, barW, 2.0);
    CGFloat clamped = (CGFloat)MAX(0.0, MIN(1.0, self.progressValue));
    CGFloat fillW = (clamped > 0.0) ? MAX(2.0, floor(barW * clamped)) : 0.0;
    self.progressFill.frame = CGRectMake(0.0, 0.0, MIN(barW, fillW), 2.0);
    if (showPct) {
        self.percentLabel.frame = CGRectMake(w - pctW, barY - 5.0, pctW, 12.0);
    }
}

@end

#pragma mark - Clean Flat List Row Cell

@interface K93BookListCell : UITableViewCell
@property (nonatomic, strong) UIView *stackEdgeBack;
@property (nonatomic, strong) UIView *thumbFrameView;
@property (nonatomic, strong) UIImageView *thumbView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, assign) BOOL isSeriesStack;
@property (nonatomic, copy) NSString *representedPath;
- (void)applyTheme:(K93Theme *)theme;
@end

@implementation K93BookListCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.opaque = YES;
        self.contentView.opaque = YES;
        self.selectedBackgroundView = [[UIView alloc] initWithFrame:CGRectZero];
        CGFloat hairline = 1.0 / [UIScreen mainScreen].scale;

        _stackEdgeBack = [[UIView alloc] initWithFrame:CGRectZero];
        _stackEdgeBack.opaque = YES;
        _stackEdgeBack.layer.borderWidth = hairline;
        _stackEdgeBack.hidden = YES;
        [self.contentView addSubview:_stackEdgeBack];

        _thumbFrameView = [[UIView alloc] initWithFrame:CGRectZero];
        _thumbFrameView.opaque = YES;
        [self.contentView addSubview:_thumbFrameView];

        _thumbView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _thumbView.contentMode = UIViewContentModeScaleAspectFill;
        _thumbView.clipsToBounds = YES; /* 0px cornerRadius = hardware scissor rect */
        _thumbView.opaque = YES;
        _thumbView.layer.borderWidth = hairline;
        [_thumbFrameView addSubview:_thumbView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.5] ?: [UIFont boldSystemFontOfSize:15.5];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        [self.contentView addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont systemFontOfSize:13.0];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.opaque = YES;
        [self.contentView addSubview:_subtitleLabel];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont boldSystemFontOfSize:10.0];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.opaque = YES;
        [self.contentView addSubview:_formatPill];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.opaque = YES;
        [self.contentView addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.opaque = YES;
        [_progressTrack addSubview:_progressFill];

        _progressLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _progressLabel.font = [UIFont systemFontOfSize:11.5];
        _progressLabel.textAlignment = NSTextAlignmentRight;
        _progressLabel.opaque = YES;
        [self.contentView addSubview:_progressLabel];
    }
    return self;
}

- (void)applyTheme:(K93Theme *)theme {
    UIColor *bg = theme.libraryCardColor;
    self.backgroundColor = bg;
    self.contentView.backgroundColor = bg;
    self.stackEdgeBack.backgroundColor = theme.libraryChipBackgroundColor;
    self.stackEdgeBack.layer.borderColor = theme.borderColor.CGColor;
    self.thumbFrameView.backgroundColor = bg;
    self.thumbView.layer.borderColor = theme.borderColor.CGColor;
    self.thumbView.backgroundColor = theme.libraryBackgroundColor;
    self.titleLabel.backgroundColor = bg;
    self.titleLabel.textColor = theme.textColor;
    self.subtitleLabel.backgroundColor = bg;
    self.subtitleLabel.textColor = theme.secondaryTextColor;
    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;
    self.progressLabel.backgroundColor = bg;
    self.progressLabel.textColor = theme.secondaryTextColor;
    self.selectedBackgroundView.backgroundColor = theme.libraryChipBackgroundColor;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.representedPath = @"";
    self.progressValue = 0.0;
    self.isSeriesStack = NO;
    self.stackEdgeBack.hidden = YES;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);

    CGFloat thumbH = h - 18.0;
    CGFloat thumbW = floor(thumbH * (2.0 / 3.0));
    if (self.isSeriesStack) {
        self.stackEdgeBack.hidden = NO;
        self.stackEdgeBack.frame = CGRectMake(20.0, 6.0, thumbW - 8.0, 4.0);
        self.thumbFrameView.frame = CGRectMake(16.0, 10.0, thumbW, thumbH - 2.0);
    } else {
        self.stackEdgeBack.hidden = YES;
        self.thumbFrameView.frame = CGRectMake(16.0, 9.0, thumbW, thumbH);
    }
    self.thumbView.frame = self.thumbFrameView.bounds;

    CGFloat textX = CGRectGetMaxX(self.thumbFrameView.frame) + 14.0;
    CGFloat rightEdge = w - 16.0;
    CGFloat pillW = self.isSeriesStack ? 56.0 : 48.0;

    self.formatPill.frame = CGRectMake(rightEdge - pillW, 14.0, pillW, 18.0);
    self.progressLabel.frame = CGRectMake(rightEdge - 56.0, h - 25.0, 56.0, 15.0);

    CGFloat titleW = MAX(80.0, rightEdge - textX - pillW - 10.0);
    self.titleLabel.frame = CGRectMake(textX, 12.0, titleW, 21.0);
    self.subtitleLabel.frame = CGRectMake(textX, 35.0, titleW, 18.0);

    CGFloat barW = MAX(80.0, rightEdge - textX - 66.0);
    self.progressTrack.frame = CGRectMake(textX, h - 18.0, barW, 2.0);
    CGFloat clamped = (CGFloat)MAX(0.0, MIN(1.0, self.progressValue));
    CGFloat fillW = (clamped > 0.0) ? MAX(2.0, floor(barW * clamped)) : 0.0;
    self.progressFill.frame = CGRectMake(0.0, 0.0, MIN(barW, fillW), 2.0);
}

@end

#pragma mark - Ordered Series / Author / Collection / Folder Detail Sheet

@interface K93BookGroupDetailViewController : UITableViewController
@property (nonatomic, copy) NSString *groupTitle;
@property (nonatomic, assign) K93ShelfEntryKind entryKind;
@property (nonatomic, assign) int64_t collectionId;
@property (nonatomic, strong) NSMutableArray<K93Book *> *books;
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, copy, nullable) void (^onSelectBook)(K93Book *book);
@property (nonatomic, copy, nullable) void (^onCollectionChanged)(void);
@property (nonatomic, copy, nullable) void (^coverLoader)(K93Book *book, CGSize size, UIImageView *iv, BOOL (^validator)(NSString *path));
@end

@implementation K93BookGroupDetailViewController

- (instancetype)initWithEntry:(K93ShelfEntry *)entry theme:(K93Theme *)theme {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _groupTitle = [entry.title copy] ?: @"Books";
        _entryKind = entry.kind;
        _collectionId = entry.collectionId;
        _books = [entry.books mutableCopy] ?: [NSMutableArray array];
        _theme = theme ?: [K93Theme currentGlobalTheme];
        self.title = _groupTitle;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.opaque = YES;
    self.tableView.rowHeight = 84.0;
    self.tableView.backgroundColor = self.theme.libraryBackgroundColor;
    self.tableView.separatorColor = self.theme.borderColor;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.tableView registerClass:[K93BookListCell class] forCellReuseIdentifier:@"GroupBookCell"];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(dismissSelf)];

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = self.theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = self.theme.elevatedColor;
        bar.tintColor = self.theme.accentColor;
        bar.translucent = NO;
        bar.titleTextAttributes = @{ NSForegroundColorAttributeName: self.theme.textColor };
    }
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.books.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93BookListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"GroupBookCell" forIndexPath:indexPath];
    K93Book *book = self.books[(NSUInteger)indexPath.row];
    cell.representedPath = book.filePath;
    cell.isSeriesStack = NO;
    [cell applyTheme:self.theme];

    NSString *baseTitle = book.title.length > 0 ? book.title : book.fileName;
    if (self.entryKind == K93ShelfEntryKindSeries && book.seriesIndex > 0.0) {
        if (fabs(book.seriesIndex - round(book.seriesIndex)) < 0.001) {
            cell.titleLabel.text = [NSString stringWithFormat:@"#%ld - %@", (long)llround(book.seriesIndex), baseTitle];
        } else {
            cell.titleLabel.text = [NSString stringWithFormat:@"#%.1f - %@", book.seriesIndex, baseTitle];
        }
    } else {
        cell.titleLabel.text = baseTitle;
    }

    cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ - %@",
                               k93_statusLabelForReadingStatus(book.readingStatus),
                               k93_progressSummaryForBook(book)];
    cell.formatPill.text = K93BookFormatBadgeTitle(book.format);
    cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:book.format];
    cell.progressValue = book.progress;
    cell.progressLabel.text = [NSString stringWithFormat:@"%.0f%%", book.progress * 100.0];
    [cell setNeedsLayout];

    if (self.coverLoader) {
        __weak K93BookListCell *weakCell = cell;
        self.coverLoader(book, CGSizeMake(48.0, 72.0), cell.thumbView, ^BOOL(NSString *path) {
            return [weakCell.representedPath isEqualToString:path];
        });
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row >= self.books.count) return;
    K93Book *book = self.books[(NSUInteger)indexPath.row];
    void (^cb)(K93Book *) = self.onSelectBook;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb(book);
    }];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    return (self.entryKind == K93ShelfEntryKindCollection && self.collectionId > 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForDeleteConfirmationButtonForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    return @"Remove";
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete &&
        self.entryKind == K93ShelfEntryKindCollection &&
        self.collectionId > 0 &&
        (NSUInteger)indexPath.row < self.books.count) {
        K93Book *book = self.books[(NSUInteger)indexPath.row];
        [[K93Database sharedDatabase] removeBookId:book.bookId fromCollectionId:self.collectionId];
        [self.books removeObjectAtIndex:(NSUInteger)indexPath.row];
        [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
        if (self.onCollectionChanged) self.onCollectionChanged();
    }
}

@end

#pragma mark - K93LibraryViewController

@interface K93LibraryViewController () <UICollectionViewDataSource, UICollectionViewDelegate,
                                        UICollectionViewDelegateFlowLayout, UITableViewDataSource,
                                        UITableViewDelegate, UISearchBarDelegate,
                                        K93BookDetailsViewControllerDelegate,
                                        K93WiFiTransferViewControllerDelegate>
@property (nonatomic, strong) NSArray<K93Book *> *allBooks;
@property (nonatomic, strong) NSArray<K93Book *> *filteredBooks;
@property (nonatomic, strong) NSArray<K93ShelfEntry *> *shelfEntries;
@property (nonatomic, strong, nullable) K93Book *continueReadingBook;
@property (nonatomic, strong) NSArray<K93Book *> *recentQuickSwitchBooks;

@property (nonatomic, assign) K93BrowseScope browseScope;
@property (nonatomic, assign) K93SortOrder sortOrder;
@property (nonatomic, assign) K93MediaScope activeMediaScope;
@property (nonatomic, assign) K93StatusFilter activeStatusFilter;
@property (nonatomic, assign) BOOL groupSeriesEnabled;
@property (nonatomic, copy) NSString *searchQuery;
@property (nonatomic, assign) BOOL isGridMode;
@property (nonatomic, assign) CGFloat lastLayoutWidth;
@property (nonatomic, strong) K93Theme *currentTheme;

@property (nonatomic, strong) UIView *controlsBar;
@property (nonatomic, strong) UIView *controlsDivider;
@property (nonatomic, strong) UISegmentedControl *browseScopeControl;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UISegmentedControl *sortControl;
@property (nonatomic, strong) UIScrollView *chipsScrollView;
@property (nonatomic, strong) NSArray<UIButton *> *mediaChipButtons;
@property (nonatomic, strong) UIButton *statusFilterButton;
@property (nonatomic, strong) UIButton *groupSeriesButton;
@property (nonatomic, strong) UIButton *createCollectionButton;

@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) K93ContinueReadingView *tableHeroView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) K93AudioMiniBarView *audioMiniBar;

@property (nonatomic, strong) UIBarButtonItem *layoutToggleItem;
@property (nonatomic, strong) UIBarButtonItem *rescanItem;
@property (nonatomic, strong) UIBarButtonItem *diagItem;
@property (nonatomic, strong) UIBarButtonItem *modulesItem;
@property (nonatomic, strong) UIBarButtonItem *themeToggleItem;
@property (nonatomic, strong) UIBarButtonItem *wifiItem;
@property (nonatomic, strong) UIBarButtonItem *opdsItem;
@property (nonatomic, strong) UIBarButtonItem *syncItem;
@property (nonatomic, strong, nullable) K93WiFiServer *wifiServer;
@property (nonatomic, strong) dispatch_queue_t coverGenQueue;
@property (nonatomic, weak, nullable) K93BookDetailsViewController *presentedDetailsVC;
@end

@implementation K93LibraryViewController

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _allBooks = @[];
        _filteredBooks = @[];
        _shelfEntries = @[];
        _recentQuickSwitchBooks = @[];
        _browseScope = K93BrowseScopeBooks;
        _sortOrder = K93SortOrderRecent;
        _activeMediaScope = K93MediaScopeAll;
        _activeStatusFilter = K93StatusFilterAll;
        _groupSeriesEnabled = YES;
        _searchQuery = @"";
        _isGridMode = YES;
        _currentTheme = [K93Theme currentGlobalTheme];
        _coverGenQueue = dispatch_queue_create("org.olekkut.k93reader.ui.covergen", DISPATCH_QUEUE_CONCURRENT);
        self.title = @"Library";
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.wifiServer stop];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return self.currentTheme.statusBarStyle;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.automaticallyAdjustsScrollViewInsets = NO;

    /* Navigation bar controls: Grid/List, Refresh, Diagnostics, Modules | Theme, Center, OPDS, Sync */
    self.layoutToggleItem = [[UIBarButtonItem alloc] initWithImage:k93_gridOrListIcon(NO)
                                                             style:UIBarButtonItemStylePlain
                                                            target:self
                                                            action:@selector(toggleLayoutMode)];
    self.layoutToggleItem.accessibilityLabel = @"Switch to List View";

    self.rescanItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                      target:self
                                                      action:@selector(reloadLibraryFromDisk)];

    self.diagItem = [[UIBarButtonItem alloc] initWithImage:k93_infoCircleIcon()
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(openDiagnosticsSheet)];
    self.diagItem.accessibilityLabel = @"About and Diagnostics";

    self.modulesItem = [[UIBarButtonItem alloc] initWithTitle:@"Modules"
                                                        style:UIBarButtonItemStylePlain
                                                       target:self
                                                       action:@selector(openModulesSheet)];
    self.modulesItem.accessibilityLabel = @"Modules and Extensions";

    self.navigationItem.leftBarButtonItems = @[self.layoutToggleItem, self.rescanItem, self.diagItem, self.modulesItem];

    self.wifiItem = [[UIBarButtonItem alloc] initWithTitle:@"Center"
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(openWiFiTransferModal)];
    self.opdsItem = [[UIBarButtonItem alloc] initWithTitle:@"OPDS"
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(openOPDSCatalogs)];
    self.syncItem = [[UIBarButtonItem alloc] initWithTitle:@"Sync"
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(openKoSyncSettings)];
    self.themeToggleItem = [[UIBarButtonItem alloc] initWithImage:k93_themeModeIcon(self.currentTheme.isDark)
                                                            style:UIBarButtonItemStylePlain
                                                           target:self
                                                           action:@selector(toggleLightDarkTheme)];
    self.themeToggleItem.accessibilityLabel = @"Toggle Light or Dark Theme";

    [self rebuildNavigationBarButtons];

    /* Top Browse Scope + Search + Sort + Media/Status Chips bar */
    self.controlsBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.controlsBar.opaque = YES;
    [self.view addSubview:self.controlsBar];

    self.controlsDivider = [[UIView alloc] initWithFrame:CGRectZero];
    self.controlsDivider.opaque = YES;
    [self.controlsBar addSubview:self.controlsDivider];

    self.browseScopeControl = [[UISegmentedControl alloc] initWithItems:@[@"Books", @"Series", @"Authors", @"Collections"]];
    self.browseScopeControl.selectedSegmentIndex = 0;
    [self.browseScopeControl addTarget:self action:@selector(browseScopeChanged:) forControlEvents:UIControlEventValueChanged];
    [self.controlsBar addSubview:self.browseScopeControl];

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    self.searchBar.placeholder = @"Search books, series, highlights, notes...";
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.delegate = self;
    [self.controlsBar addSubview:self.searchBar];

    self.sortControl = [[UISegmentedControl alloc] initWithItems:@[@"Recent", @"Title", @"Author", @"Size"]];
    self.sortControl.selectedSegmentIndex = 0;
    [self.sortControl addTarget:self action:@selector(sortChanged:) forControlEvents:UIControlEventValueChanged];
    [self.controlsBar addSubview:self.sortControl];

    self.chipsScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.chipsScrollView.opaque = YES;
    self.chipsScrollView.showsHorizontalScrollIndicator = NO;
    self.chipsScrollView.showsVerticalScrollIndicator = NO;
    self.chipsScrollView.alwaysBounceHorizontal = YES;
    [self.controlsBar addSubview:self.chipsScrollView];

    [self rebuildFilterChips];

    /* Grid View (UICollectionView with 92pt Continue Reading Strip header) */
    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.minimumInteritemSpacing = 18.0;
    flow.minimumLineSpacing = 22.0;
    flow.sectionInset = UIEdgeInsetsMake(12.0, 18.0, 26.0, 18.0);

    self.collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    self.collectionView.opaque = YES;
    self.collectionView.alwaysBounceVertical = YES;
    self.collectionView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    [self.collectionView registerClass:[K93BookGridCell class] forCellWithReuseIdentifier:@"BookGridCell"];
    [self.collectionView registerClass:[K93ContinueReadingHeaderView class]
            forSupplementaryViewOfKind:UICollectionElementKindSectionHeader
                   withReuseIdentifier:@"ContinueReadingHeader"];
    UILongPressGestureRecognizer *gridLP =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleGridLongPress:)];
    [self.collectionView addGestureRecognizer:gridLP];
    [self.view addSubview:self.collectionView];

    /* List View (UITableView with 92pt Continue Reading Strip tableHeaderView) */
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.opaque = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 84.0;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    self.tableView.hidden = YES;
    [self.tableView registerClass:[K93BookListCell class] forCellReuseIdentifier:@"BookListCell"];
    UILongPressGestureRecognizer *listLP =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleListLongPress:)];
    [self.tableView addGestureRecognizer:listLP];
    [self.view addSubview:self.tableView];

    self.tableHeroView = [[K93ContinueReadingView alloc] initWithFrame:CGRectMake(0.0, 0.0, 768.0, kK93ContinueStripHeight)];
    __weak typeof(self) weakSelf = self;
    self.tableHeroView.onResumeTapped = ^{
        [weakSelf openBook:weakSelf.continueReadingBook];
    };
    self.tableHeroView.onRecentTapped = ^(NSInteger idx) {
        if (idx >= 0 && (NSUInteger)idx < weakSelf.recentQuickSwitchBooks.count) {
            [weakSelf openBook:weakSelf.recentQuickSwitchBooks[(NSUInteger)idx]];
        }
    };

    /* Empty state label */
    self.emptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.font = [UIFont systemFontOfSize:15.5];
    self.emptyLabel.opaque = YES;
    self.emptyLabel.hidden = YES;
    [self.view addSubview:self.emptyLabel];

    /* 56pt Persistent Bottom Audiobook Mini-Bar */
    self.audioMiniBar = [[K93AudioMiniBarView alloc] initWithFrame:CGRectZero];
    self.audioMiniBar.hidden = YES;
    self.audioMiniBar.onBodyTapped = ^{
        K93Book *activeBook = [K93AudiobookSession sharedSession].book;
        if (activeBook) {
            [weakSelf presentAudiobookSheetForBook:activeBook];
        }
    };
    self.audioMiniBar.onSkipBackTapped = ^{
        [[K93AudiobookSession sharedSession] skipBackward:15.0];
    };
    self.audioMiniBar.onPlayPauseTapped = ^{
        [[K93AudiobookSession sharedSession] togglePlayPause];
    };
    self.audioMiniBar.onCloseTapped = ^{
        [[K93AudiobookSession sharedSession] closeSession];
    };
    [self.view addSubview:self.audioMiniBar];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleLibraryChangedNotification:)
                                                 name:K93LibraryDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleThemeChangedNotification:)
                                                 name:K93ThemeDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleModuleRegistryChangedNotification:)
                                                 name:K93ModuleRegistryDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAudiobookSessionChanged:)
                                                 name:K93AudiobookSessionStateDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAudiobookSessionChanged:)
                                                 name:K93AudiobookSessionTimeDidChangeNotification
                                               object:nil];

    [self applyTheme:[K93Theme currentGlobalTheme]];
    [self updateAudioMiniBarVisibilityAndContent];

    /* Non-blocking launch: load existing SQLite rows immediately, then scan delta in background */
    [self reloadBooksFromDatabase];
    [self reloadLibraryFromDisk];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    K93Theme *latest = [K93Theme currentGlobalTheme];
    if (latest.mode != self.currentTheme.mode) {
        [self applyTheme:latest];
    }
    [self rebuildNavigationBarButtons];
    [self rebuildFilterChips];
    [self reloadBooksFromDatabase];
    [self updateAudioMiniBarVisibilityAndContent];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = CGRectGetWidth(self.view.bounds);
    CGFloat h = CGRectGetHeight(self.view.bounds);
    CGFloat topY = self.topLayoutGuide.length;

    BOOL wide = (w >= 680.0);
    CGFloat scopeRowH = 40.0;
    CGFloat searchRowH = wide ? 46.0 : 84.0;
    CGFloat chipsH = 38.0;
    CGFloat barH = scopeRowH + searchRowH + chipsH;
    self.controlsBar.frame = CGRectMake(0.0, topY, w, barH);
    CGFloat hairline = 1.0 / [UIScreen mainScreen].scale;
    self.controlsDivider.frame = CGRectMake(0.0, barH - hairline, w, hairline);

    CGFloat scopeW = MIN(w - 32.0, 480.0);
    self.browseScopeControl.frame = CGRectMake(floor((w - scopeW) * 0.5), 6.0, scopeW, 28.0);

    if (wide) {
        CGFloat sortW = 280.0;
        self.searchBar.frame = CGRectMake(10.0, scopeRowH + 1.0, w - sortW - 32.0, 44.0);
        self.sortControl.frame = CGRectMake(w - sortW - 16.0, scopeRowH + 8.0, sortW, 30.0);
    } else {
        self.searchBar.frame = CGRectMake(8.0, scopeRowH, w - 16.0, 44.0);
        self.sortControl.frame = CGRectMake(14.0, scopeRowH + 46.0, w - 28.0, 30.0);
    }

    self.chipsScrollView.frame = CGRectMake(0.0, scopeRowH + searchRowH, w, chipsH);
    [self layoutChipButtons];

    CGRect bodyFrame = CGRectMake(0.0, topY + barH, w, MAX(0.0, h - topY - barH));
    self.collectionView.frame = bodyFrame;
    self.tableView.frame = bodyFrame;
    self.emptyLabel.frame = CGRectInset(bodyFrame, 44.0, 44.0);

    BOOL showMiniBar = [K93AudiobookSession sharedSession].hasActiveBook;
    self.audioMiniBar.hidden = !showMiniBar;
    self.audioMiniBar.frame = CGRectMake(0.0, h - kK93AudioMiniBarHeight, w, kK93AudioMiniBarHeight);
    CGFloat bottomInset = showMiniBar ? kK93AudioMiniBarHeight : 0.0;
    UIEdgeInsets curColInset = self.collectionView.contentInset;
    if (fabs(curColInset.bottom - bottomInset) > 0.5) {
        curColInset.bottom = bottomInset;
        self.collectionView.contentInset = curColInset;
        self.collectionView.scrollIndicatorInsets = curColInset;
    }
    UIEdgeInsets curTblInset = self.tableView.contentInset;
    if (fabs(curTblInset.bottom - bottomInset) > 0.5) {
        curTblInset.bottom = bottomInset;
        self.tableView.contentInset = curTblInset;
        self.tableView.scrollIndicatorInsets = curTblInset;
    }

    if (fabs(w - self.lastLayoutWidth) > 0.5) {
        self.lastLayoutWidth = w;
        [self updateTableHeroHeaderForWidth:w];
        [self.collectionView.collectionViewLayout invalidateLayout];
    }
}

- (void)rebuildNavigationBarButtons {
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    NSMutableArray<UIBarButtonItem *> *rightItems = [NSMutableArray array];
    [rightItems addObject:self.themeToggleItem];
    if ([reg isModuleEnabled:K93ModuleIdControlCenter]) {
        self.wifiItem.title = self.wifiServer.isRunning ? @"Center ON" : @"Center";
        [rightItems addObject:self.wifiItem];
    }
    if ([reg isModuleEnabled:K93ModuleIdOPDS]) {
        [rightItems addObject:self.opdsItem];
    }
    if ([reg isModuleEnabled:K93ModuleIdKoSync]) {
        [rightItems addObject:self.syncItem];
    }
    self.navigationItem.rightBarButtonItems = rightItems;
}

- (UIButton *)makeFlatChipButtonWithTitle:(NSString *)title tag:(NSInteger)tag action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.tag = tag;
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:12.5] ?: [UIFont boldSystemFontOfSize:12.5];
    btn.layer.cornerRadius = 4.0;
    btn.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
    btn.clipsToBounds = NO; /* Never clipsToBounds + cornerRadius > 0 */
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)rebuildFilterChips {
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    NSArray<NSNumber *> *enabledScopes = k93_enabledMediaScopes(reg);

    if (!k93_isMediaScopeEnabledInRegistry(self.activeMediaScope, reg)) {
        self.activeMediaScope = K93MediaScopeAll;
    }

    for (UIView *sub in [self.chipsScrollView.subviews copy]) {
        [sub removeFromSuperview];
    }

    NSMutableArray<UIButton *> *buttons = [NSMutableArray arrayWithCapacity:enabledScopes.count];
    for (NSNumber *scopeNum in enabledScopes) {
        K93MediaScope sc = (K93MediaScope)scopeNum.integerValue;
        UIButton *btn = [self makeFlatChipButtonWithTitle:k93_titleForMediaScope(sc)
                                                      tag:(NSInteger)sc
                                                   action:@selector(mediaScopeChipTapped:)];
        [self.chipsScrollView addSubview:btn];
        [buttons addObject:btn];
    }
    self.mediaChipButtons = buttons;

    NSString *statusTitle = [NSString stringWithFormat:@"Status: %@", k93_titleForStatusFilter(self.activeStatusFilter)];
    self.statusFilterButton = [self makeFlatChipButtonWithTitle:statusTitle
                                                            tag:100
                                                         action:@selector(statusFilterTapped:)];
    [self.chipsScrollView addSubview:self.statusFilterButton];

    self.groupSeriesButton = [self makeFlatChipButtonWithTitle:(self.groupSeriesEnabled ? @"Group Series: ON" : @"Group Series: OFF")
                                                           tag:101
                                                        action:@selector(groupSeriesToggled:)];
    [self.chipsScrollView addSubview:self.groupSeriesButton];

    self.createCollectionButton = [self makeFlatChipButtonWithTitle:@"+ New Collection"
                                                             tag:102
                                                          action:@selector(promptNewCollection)];
    [self.chipsScrollView addSubview:self.createCollectionButton];

    [self layoutChipButtons];
    [self updateChipAppearance];
}

- (void)handleModuleRegistryChangedNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
        if (![reg isModuleEnabled:K93ModuleIdControlCenter] && self.wifiServer.isRunning) {
            [self.wifiServer stop];
            self.wifiServer = nil;
        }
        [self rebuildNavigationBarButtons];
        [self rebuildFilterChips];
        [self reloadBooksFromDatabase];
    });
}

- (void)layoutChipButtons {
    CGFloat x = 16.0;
    CGFloat y = 5.0;
    CGFloat chipH = 28.0;

    for (UIButton *btn in self.mediaChipButtons) {
        NSString *title = [btn titleForState:UIControlStateNormal] ?: @"";
        CGSize textSize = [title sizeWithAttributes:@{ NSFontAttributeName: btn.titleLabel.font }];
        CGFloat chipW = ceil(textSize.width) + 24.0;
        btn.frame = CGRectMake(x, y, chipW, chipH);
        x += chipW + 8.0;
    }

    x += 6.0;

    NSString *stTitle = [self.statusFilterButton titleForState:UIControlStateNormal] ?: @"";
    CGFloat stW = ceil([stTitle sizeWithAttributes:@{ NSFontAttributeName: self.statusFilterButton.titleLabel.font }].width) + 22.0;
    self.statusFilterButton.frame = CGRectMake(x, y, stW, chipH);
    x += stW + 8.0;

    BOOL showGroupSeries = (self.browseScope == K93BrowseScopeBooks);
    self.groupSeriesButton.hidden = !showGroupSeries;
    if (showGroupSeries) {
        NSString *gsTitle = [self.groupSeriesButton titleForState:UIControlStateNormal] ?: @"";
        CGFloat gsW = ceil([gsTitle sizeWithAttributes:@{ NSFontAttributeName: self.groupSeriesButton.titleLabel.font }].width) + 22.0;
        self.groupSeriesButton.frame = CGRectMake(x, y, gsW, chipH);
        x += gsW + 8.0;
    }

    BOOL showNewCol = (self.browseScope == K93BrowseScopeCollections);
    self.createCollectionButton.hidden = !showNewCol;
    if (showNewCol) {
        NSString *ncTitle = [self.createCollectionButton titleForState:UIControlStateNormal] ?: @"";
        CGFloat ncW = ceil([ncTitle sizeWithAttributes:@{ NSFontAttributeName: self.createCollectionButton.titleLabel.font }].width) + 22.0;
        self.createCollectionButton.frame = CGRectMake(x, y, ncW, chipH);
        x += ncW + 8.0;
    }

    self.chipsScrollView.contentSize = CGSizeMake(x + 8.0, CGRectGetHeight(self.chipsScrollView.bounds));
}

#pragma mark - Theme Styling

- (void)applyTheme:(K93Theme *)theme {
    self.currentTheme = theme ?: [K93Theme currentGlobalTheme];

    UIColor *bg = self.currentTheme.libraryBackgroundColor;
    self.view.backgroundColor = bg;
    self.controlsBar.backgroundColor = bg;
    self.chipsScrollView.backgroundColor = bg;
    self.controlsDivider.backgroundColor = self.currentTheme.borderColor;
    self.collectionView.backgroundColor = bg;
    self.tableView.backgroundColor = bg;
    self.tableView.separatorColor = self.currentTheme.borderColor;
    self.emptyLabel.backgroundColor = bg;
    self.emptyLabel.textColor = self.currentTheme.secondaryTextColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = self.currentTheme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = self.currentTheme.elevatedColor;
        bar.tintColor = self.currentTheme.accentColor;
        bar.translucent = NO;
        UIFont *titleFont = [UIFont fontWithName:@"Georgia-Bold" size:18.5] ?: [UIFont boldSystemFontOfSize:18.5];
        bar.titleTextAttributes = @{
            NSForegroundColorAttributeName: self.currentTheme.textColor,
            NSFontAttributeName: titleFont
        };
    }

    self.themeToggleItem.image = k93_themeModeIcon(self.currentTheme.isDark);
    self.browseScopeControl.tintColor = self.currentTheme.accentColor;
    self.sortControl.tintColor = self.currentTheme.accentColor;

    self.searchBar.barStyle = self.currentTheme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
    self.searchBar.tintColor = self.currentTheme.accentColor;
    self.searchBar.keyboardAppearance = self.currentTheme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    [self styleSearchBarTextField];

    [self.audioMiniBar applyTheme:self.currentTheme];
    [self updateChipAppearance];
    [self updateHeroBannerContent];
    [self.collectionView reloadData];
    [self.tableView reloadData];
    [self setNeedsStatusBarAppearanceUpdate];
}

- (void)styleSearchBarTextField {
    for (UIView *sub in self.searchBar.subviews) {
        for (UIView *inner in sub.subviews) {
            if ([inner isKindOfClass:[UITextField class]]) {
                UITextField *tf = (UITextField *)inner;
                tf.textColor = self.currentTheme.textColor;
                tf.backgroundColor = self.currentTheme.libraryChipBackgroundColor;
                if (tf.placeholder.length > 0) {
                    tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:tf.placeholder
                                                                               attributes:@{ NSForegroundColorAttributeName: self.currentTheme.secondaryTextColor }];
                }
            }
        }
    }
}

- (void)styleChipButton:(UIButton *)btn selected:(BOOL)selected {
    if (!btn) return;
    if (selected) {
        btn.backgroundColor = self.currentTheme.libraryChipSelectedColor;
        [btn setTitleColor:self.currentTheme.libraryChipSelectedTextColor forState:UIControlStateNormal];
        btn.layer.borderColor = self.currentTheme.libraryChipSelectedColor.CGColor;
    } else {
        btn.backgroundColor = self.currentTheme.libraryChipBackgroundColor;
        [btn setTitleColor:self.currentTheme.textColor forState:UIControlStateNormal];
        btn.layer.borderColor = self.currentTheme.borderColor.CGColor;
    }
}

- (void)updateChipAppearance {
    for (UIButton *btn in self.mediaChipButtons) {
        [self styleChipButton:btn selected:(btn.tag == (NSInteger)self.activeMediaScope)];
    }
    [self.statusFilterButton setTitle:[NSString stringWithFormat:@"Status: %@", k93_titleForStatusFilter(self.activeStatusFilter)]
                             forState:UIControlStateNormal];
    [self styleChipButton:self.statusFilterButton selected:(self.activeStatusFilter != K93StatusFilterAll)];

    [self.groupSeriesButton setTitle:(self.groupSeriesEnabled ? @"Group Series: ON" : @"Group Series: OFF")
                            forState:UIControlStateNormal];
    [self styleChipButton:self.groupSeriesButton selected:self.groupSeriesEnabled];

    [self styleChipButton:self.createCollectionButton selected:NO];
    [self layoutChipButtons];
}

- (void)handleThemeChangedNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self applyTheme:[K93Theme currentGlobalTheme]];
    });
}

- (void)toggleLightDarkTheme {
    K93ThemeMode nextMode = self.currentTheme.isDark ? K93ThemeModeDay : K93ThemeModeNight;
    [K93Theme setSavedGlobalThemeMode:nextMode];
    [self applyTheme:[K93Theme themeForMode:nextMode]];
}

#pragma mark - Data Loading, FTS4 Search & Shelf Entry Building

- (void)reloadLibraryFromDisk {
    __weak typeof(self) weakSelf = self;
    [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:^(NSArray<K93Book *> *books) {
        (void)books;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf reloadBooksFromDatabase];
        });
    }];
}

- (K93ShelfEntry *)seriesEntryForName:(NSString *)seriesName books:(NSArray<K93Book *> *)rawBooks {
    NSArray<K93Book *> *sorted = k93_sortSeriesVolumes(rawBooks);
    K93Book *lead = sorted.firstObject;
    double bestOpened = 0.0;
    double sumProg = 0.0;
    for (K93Book *b in sorted) {
        sumProg += MAX(0.0, MIN(1.0, b.progress));
        if (b.lastOpened > bestOpened) {
            bestOpened = b.lastOpened;
            lead = b;
        }
    }
    K93ShelfEntry *entry = [[K93ShelfEntry alloc] init];
    entry.kind = K93ShelfEntryKindSeries;
    entry.title = seriesName;
    entry.leadBook = lead;
    entry.books = sorted;
    entry.progress = (sorted.count > 0) ? (sumProg / (double)sorted.count) : 0.0;
    entry.badgeText = [NSString stringWithFormat:@"%lu vols", (unsigned long)sorted.count];
    NSString *author = lead.author.length > 0 ? lead.author : @"Series";
    entry.subtitle = [NSString stringWithFormat:@"%@ - %lu volumes", author, (unsigned long)sorted.count];
    return entry;
}

- (NSArray<K93ShelfEntry *> *)buildShelfEntriesFromBooks:(NSArray<K93Book *> *)books {
    NSMutableArray<K93ShelfEntry *> *entries = [NSMutableArray array];

    if (self.browseScope == K93BrowseScopeBooks) {
        BOOL collapseSeries = (self.groupSeriesEnabled && self.searchQuery.length == 0);
        if (!collapseSeries) {
            for (K93Book *b in books) {
                K93ShelfEntry *e = [[K93ShelfEntry alloc] init];
                e.kind = K93ShelfEntryKindBook;
                e.leadBook = b;
                e.books = @[b];
                e.title = b.title.length > 0 ? b.title : b.fileName;
                e.subtitle = b.author.length > 0 ? b.author : k93_formatFileSize(b.fileSize);
                e.badgeText = K93BookFormatBadgeTitle(b.format);
                e.progress = b.progress;
                [entries addObject:e];
            }
            return entries;
        }

        /* Group books by lowercase seriesName; collapse any series with >= 2 volumes */
        NSMutableDictionary<NSString *, NSMutableArray<K93Book *> *> *bySeries = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSString *> *displaySeriesName = [NSMutableDictionary dictionary];
        for (K93Book *b in books) {
            if (b.seriesName.length > 0) {
                NSString *key = b.seriesName.lowercaseString;
                NSMutableArray *arr = bySeries[key];
                if (!arr) {
                    arr = [NSMutableArray array];
                    bySeries[key] = arr;
                    displaySeriesName[key] = b.seriesName;
                }
                [arr addObject:b];
            }
        }

        NSMutableSet<NSString *> *emittedSeries = [NSMutableSet set];
        for (K93Book *b in books) {
            if (b.seriesName.length > 0) {
                NSString *key = b.seriesName.lowercaseString;
                NSArray<K93Book *> *group = bySeries[key];
                if (group.count >= 2) {
                    if (![emittedSeries containsObject:key]) {
                        [emittedSeries addObject:key];
                        [entries addObject:[self seriesEntryForName:displaySeriesName[key] books:group]];
                    }
                    continue;
                }
            }
            K93ShelfEntry *e = [[K93ShelfEntry alloc] init];
            e.kind = K93ShelfEntryKindBook;
            e.leadBook = b;
            e.books = @[b];
            e.title = b.title.length > 0 ? b.title : b.fileName;
            e.subtitle = b.author.length > 0 ? b.author : k93_formatFileSize(b.fileSize);
            e.badgeText = K93BookFormatBadgeTitle(b.format);
            e.progress = b.progress;
            [entries addObject:e];
        }
        return entries;
    }

    if (self.browseScope == K93BrowseScopeSeries) {
        NSMutableDictionary<NSString *, NSMutableArray<K93Book *> *> *bySeries = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSString *> *displayNames = [NSMutableDictionary dictionary];
        for (K93Book *b in books) {
            if (b.seriesName.length == 0) continue;
            NSString *key = b.seriesName.lowercaseString;
            NSMutableArray *arr = bySeries[key];
            if (!arr) {
                arr = [NSMutableArray array];
                bySeries[key] = arr;
                displayNames[key] = b.seriesName;
            }
            [arr addObject:b];
        }
        NSArray<NSString *> *keys = [[bySeries allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        for (NSString *key in keys) {
            [entries addObject:[self seriesEntryForName:displayNames[key] books:bySeries[key]]];
        }
        return entries;
    }

    if (self.browseScope == K93BrowseScopeAuthors) {
        NSMutableDictionary<NSString *, NSMutableArray<K93Book *> *> *byAuthor = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSString *> *displayAuthors = [NSMutableDictionary dictionary];
        for (K93Book *b in books) {
            NSString *aName = b.author.length > 0 ? b.author : @"Unknown Author";
            NSString *key = aName.lowercaseString;
            NSMutableArray *arr = byAuthor[key];
            if (!arr) {
                arr = [NSMutableArray array];
                byAuthor[key] = arr;
                displayAuthors[key] = aName;
            }
            [arr addObject:b];
        }
        NSArray<NSString *> *keys = [[byAuthor allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        for (NSString *key in keys) {
            NSArray<K93Book *> *group = byAuthor[key];
            double sumProg = 0.0;
            for (K93Book *b in group) sumProg += MAX(0.0, MIN(1.0, b.progress));
            K93ShelfEntry *e = [[K93ShelfEntry alloc] init];
            e.kind = K93ShelfEntryKindAuthor;
            e.title = displayAuthors[key];
            e.leadBook = group.firstObject;
            e.books = group;
            e.progress = (group.count > 0) ? (sumProg / (double)group.count) : 0.0;
            e.badgeText = [NSString stringWithFormat:@"%lu", (unsigned long)group.count];
            e.subtitle = [NSString stringWithFormat:@"%lu %@", (unsigned long)group.count, (group.count == 1 ? @"book" : @"books")];
            [entries addObject:e];
        }
        return entries;
    }

    /* Collections scope: User collections + Folders mirroring disk folder_relpath */
    K93Database *db = [K93Database sharedDatabase];
    NSSet<NSNumber *> *allowedIds = nil;
    {
        NSMutableSet<NSNumber *> *set = [NSMutableSet setWithCapacity:books.count];
        for (K93Book *b in books) [set addObject:@(b.bookId)];
        allowedIds = set;
    }

    NSArray<K93Collection *> *collections = [db allCollections];
    for (K93Collection *col in collections) {
        NSArray<K93Book *> *colBooks = [db booksInCollectionId:col.collectionId];
        NSMutableArray<K93Book *> *visible = [NSMutableArray array];
        double sumProg = 0.0;
        for (K93Book *b in colBooks) {
            if ([allowedIds containsObject:@(b.bookId)]) {
                [visible addObject:b];
                sumProg += MAX(0.0, MIN(1.0, b.progress));
            }
        }
        K93ShelfEntry *e = [[K93ShelfEntry alloc] init];
        e.kind = K93ShelfEntryKindCollection;
        e.collectionId = col.collectionId;
        e.title = col.name;
        e.leadBook = visible.firstObject;
        e.books = visible;
        e.progress = (visible.count > 0) ? (sumProg / (double)visible.count) : 0.0;
        e.badgeText = @"COL";
        e.subtitle = [NSString stringWithFormat:@"Collection - %lu %@",
                      (unsigned long)visible.count, (visible.count == 1 ? @"book" : @"books")];
        [entries addObject:e];
    }

    /* Folders rows inside Collections mirroring disk subpaths */
    NSMutableDictionary<NSString *, NSMutableArray<K93Book *> *> *byFolder = [NSMutableDictionary dictionary];
    for (K93Book *b in books) {
        if (b.folderRelPath.length == 0) continue;
        NSMutableArray *arr = byFolder[b.folderRelPath];
        if (!arr) {
            arr = [NSMutableArray array];
            byFolder[b.folderRelPath] = arr;
        }
        [arr addObject:b];
    }
    NSArray<NSString *> *folderKeys = [[byFolder allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    for (NSString *rel in folderKeys) {
        NSArray<K93Book *> *fBooks = byFolder[rel];
        double sumProg = 0.0;
        for (K93Book *b in fBooks) sumProg += MAX(0.0, MIN(1.0, b.progress));
        K93ShelfEntry *e = [[K93ShelfEntry alloc] init];
        e.kind = K93ShelfEntryKindFolder;
        e.folderRelPath = rel;
        e.title = [NSString stringWithFormat:@"Folder: %@", rel];
        e.leadBook = fBooks.firstObject;
        e.books = fBooks;
        e.progress = (fBooks.count > 0) ? (sumProg / (double)fBooks.count) : 0.0;
        e.badgeText = @"DIR";
        e.subtitle = [NSString stringWithFormat:@"Disk folder - %lu %@",
                      (unsigned long)fBooks.count, (fBooks.count == 1 ? @"item" : @"items")];
        [entries addObject:e];
    }

    return entries;
}

- (void)reloadBooksFromDatabase {
    K93LibraryManager *mgr = [K93LibraryManager sharedManager];
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];

    /* Unfiltered recent list for 92pt Continue Reading Strip (active + up to 2 recent covers) */
    NSArray<K93Book *> *rawRecent = [mgr booksSortedBy:K93SortOrderRecent searchQuery:@""] ?: @[];
    NSMutableArray<K93Book *> *recentAll = [NSMutableArray arrayWithCapacity:rawRecent.count];
    for (K93Book *b in rawRecent) {
        if ([reg isBookFormatEnabled:b.format]) {
            [recentAll addObject:b];
        }
    }
    self.allBooks = recentAll;

    /* Pick active book + up to 2 quick-switch recent books */
    NSMutableArray<K93Book *> *openedOrdered = [NSMutableArray array];
    for (K93Book *b in recentAll) {
        if (b.lastOpened > 0.0) {
            [openedOrdered addObject:b];
        }
    }
    [openedOrdered sortUsingComparator:^NSComparisonResult(K93Book *a, K93Book *b) {
        if (a.lastOpened > b.lastOpened) return NSOrderedAscending;
        if (a.lastOpened < b.lastOpened) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    K93Book *hero = openedOrdered.firstObject ?: recentAll.firstObject;
    self.continueReadingBook = hero;

    NSMutableArray<K93Book *> *quickRecents = [NSMutableArray arrayWithCapacity:2];
    for (K93Book *b in openedOrdered) {
        if (hero && b.bookId == hero.bookId) continue;
        [quickRecents addObject:b];
        if (quickRecents.count == 2) break;
    }
    if (quickRecents.count < 2) {
        for (K93Book *b in recentAll) {
            if (hero && b.bookId == hero.bookId) continue;
            BOOL already = NO;
            for (K93Book *q in quickRecents) {
                if (q.bookId == b.bookId) { already = YES; break; }
            }
            if (!already) {
                [quickRecents addObject:b];
                if (quickRecents.count == 2) break;
            }
        }
    }
    self.recentQuickSwitchBooks = quickRecents;

    /* FTS4-backed sorted query + Human Media Scope + Reading Status filter */
    NSArray<K93Book *> *queried = [mgr booksSortedBy:self.sortOrder searchQuery:self.searchQuery] ?: @[];
    NSMutableArray<K93Book *> *matched = [NSMutableArray arrayWithCapacity:queried.count];
    for (K93Book *b in queried) {
        if (![reg isBookFormatEnabled:b.format]) continue;
        if (self.activeMediaScope != K93MediaScopeAll &&
            K93MediaScopeForBookFormat(b.format) != self.activeMediaScope) {
            continue;
        }
        if (!k93_bookMatchesStatusFilter(b, self.activeStatusFilter)) {
            continue;
        }
        [matched addObject:b];
    }
    self.filteredBooks = matched;
    self.shelfEntries = [self buildShelfEntriesFromBooks:matched];

    if (self.shelfEntries.count == 0) {
        if (self.allBooks.count == 0) {
            self.emptyLabel.text = @"Your library is empty.\nTap Center or OPDS above to add Books, Documents, Comics, or Audiobooks.";
        } else if (self.searchQuery.length > 0) {
            self.emptyLabel.text = [NSString stringWithFormat:@"No books, series, or notes match \"%@\".", self.searchQuery];
        } else if (self.browseScope == K93BrowseScopeSeries) {
            self.emptyLabel.text = @"No series detected yet.\nAdd EPUB/FB2/CBZ books with series metadata or upload folders via Center.";
        } else if (self.browseScope == K93BrowseScopeCollections) {
            self.emptyLabel.text = @"No collections or subfolders yet.\nTap + New Collection above or long-press any book to organize.";
        } else {
            self.emptyLabel.text = [NSString stringWithFormat:@"No %@ items match the current filter.",
                                    k93_titleForMediaScope(self.activeMediaScope)];
        }
        self.emptyLabel.hidden = NO;
    } else {
        self.emptyLabel.hidden = YES;
    }

    [self updateHeroBannerContent];
    [self updateTableHeroHeaderForWidth:CGRectGetWidth(self.view.bounds)];
    [self.collectionView.collectionViewLayout invalidateLayout];
    [self.collectionView reloadData];
    [self.tableView reloadData];
}

- (BOOL)shouldShowContinueReadingHero {
    return (self.continueReadingBook != nil &&
            self.allBooks.count > 0 &&
            self.browseScope == K93BrowseScopeBooks &&
            self.searchQuery.length == 0 &&
            self.activeMediaScope == K93MediaScopeAll &&
            self.activeStatusFilter == K93StatusFilterAll);
}

- (void)configureHeroView:(K93ContinueReadingView *)heroView {
    if (!heroView || !self.continueReadingBook) return;
    K93Book *hero = self.continueReadingBook;
    NSArray<K93Book *> *recents = self.recentQuickSwitchBooks;
    [heroView configureWithPrimaryBook:hero recentBooks:recents theme:self.currentTheme];

    __weak K93ContinueReadingView *weakHero = heroView;
    [self loadCoverForBook:hero
                targetSize:CGSizeMake(104.0, 156.0)
                  intoView:heroView.coverImageView
             pathValidator:^BOOL(NSString *path) {
                 return [weakHero.representedPath isEqualToString:path];
             }];
    if (recents.count > 0) {
        [self loadCoverForBook:recents[0]
                    targetSize:CGSizeMake(96.0, 144.0)
                      intoView:heroView.recentCover1
                 pathValidator:^BOOL(NSString *path) {
                     return [weakHero.recentPath1 isEqualToString:path];
                 }];
    }
    if (recents.count > 1) {
        [self loadCoverForBook:recents[1]
                    targetSize:CGSizeMake(96.0, 144.0)
                      intoView:heroView.recentCover2
                 pathValidator:^BOOL(NSString *path) {
                     return [weakHero.recentPath2 isEqualToString:path];
                 }];
    }
}

- (void)updateHeroBannerContent {
    if (![self shouldShowContinueReadingHero]) return;
    [self configureHeroView:self.tableHeroView];
}

- (void)updateTableHeroHeaderForWidth:(CGFloat)width {
    if ([self shouldShowContinueReadingHero]) {
        CGFloat w = MAX(320.0, width);
        self.tableHeroView.frame = CGRectMake(0.0, 0.0, w, kK93ContinueStripHeight);
        if (self.tableView.tableHeaderView != self.tableHeroView) {
            self.tableView.tableHeaderView = self.tableHeroView;
        }
    } else if (self.tableView.tableHeaderView != nil) {
        self.tableView.tableHeaderView = nil;
    }
}

- (void)handleLibraryChangedNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadBooksFromDatabase];
    });
}

- (void)handleAudiobookSessionChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateAudioMiniBarVisibilityAndContent];
    });
}

- (void)updateAudioMiniBarVisibilityAndContent {
    K93AudiobookSession *session = [K93AudiobookSession sharedSession];
    BOOL active = session.hasActiveBook;
    BOOL visibilityChanged = (self.audioMiniBar.hidden == active);
    if (active) {
        [self.audioMiniBar configureWithSession:session];
    }
    if (visibilityChanged) {
        [self.view setNeedsLayout];
    }
}

- (void)presentAudiobookSheetForBook:(K93Book *)book {
    if (!book) return;
    [[K93MemoryCoordinator sharedCoordinator] notifyDidEnterReader];
    UINavigationController *nav = [K93AudioPlayerViewController modalSheetNavigationControllerForBook:book];
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Async Cover Loading + Typographic Fallback

- (void)loadCoverForBook:(K93Book *)book
              targetSize:(CGSize)targetSize
                intoView:(UIImageView *)imageView
           pathValidator:(BOOL (^)(NSString *path))validator {
    if (!book || !imageView) return;
    NSString *targetPath = [book.filePath copy] ?: @"";
    K93LibraryManager *mgr = [K93LibraryManager sharedManager];

    UIImage *cachedEmbedded = [mgr cachedCoverImageForBook:book];
    if (cachedEmbedded) {
        imageView.image = cachedEmbedded;
        return;
    }

    UIImage *cachedGen = [[K93BookCoverGenerator sharedGenerator] cachedCoverImageForBook:book size:targetSize];
    if (cachedGen) {
        imageView.image = cachedGen;
        if ([mgr isKnownCoverMissForBook:book]) {
            return;
        }
    } else {
        imageView.image = nil;
    }

    __weak typeof(self) weakSelf = self;
    __weak UIImageView *weakImageView = imageView;
    [mgr coverImageForBook:book
                targetSize:targetSize
                completion:^(UIImage * _Nullable embeddedImg) {
        if (embeddedImg) {
            dispatch_block_t applyEmbedded = ^{
                UIImageView *iv = weakImageView;
                if (iv && validator && validator(targetPath)) {
                    iv.image = embeddedImg;
                }
            };
            if ([NSThread isMainThread]) {
                applyEmbedded();
            } else {
                dispatch_async(dispatch_get_main_queue(), applyEmbedded);
            }
            return;
        }

        if (cachedGen) return;
        dispatch_queue_t q = weakSelf.coverGenQueue;
        if (!q) return;
        dispatch_async(q, ^{
            UIImage *generated = [[K93BookCoverGenerator sharedGenerator] coverImageForBook:book size:targetSize];
            dispatch_async(dispatch_get_main_queue(), ^{
                UIImageView *iv = weakImageView;
                if (iv && validator && validator(targetPath)) {
                    iv.image = generated;
                }
            });
        });
    }];
}

#pragma mark - Actions

- (void)toggleLayoutMode {
    self.isGridMode = !self.isGridMode;
    self.collectionView.hidden = !self.isGridMode;
    self.tableView.hidden = self.isGridMode;
    self.layoutToggleItem.image = k93_gridOrListIcon(!self.isGridMode);
    self.layoutToggleItem.accessibilityLabel = self.isGridMode ? @"Switch to List View" : @"Switch to Grid View";
    if (self.isGridMode) {
        [self.collectionView reloadData];
    } else {
        [self updateTableHeroHeaderForWidth:CGRectGetWidth(self.view.bounds)];
        [self.tableView reloadData];
    }
}

- (void)browseScopeChanged:(UISegmentedControl *)sender {
    self.browseScope = (K93BrowseScope)sender.selectedSegmentIndex;
    [self updateChipAppearance];
    [self reloadBooksFromDatabase];
}

- (void)sortChanged:(UISegmentedControl *)sender {
    self.sortOrder = k93_sortOrderForSegmentIndex(sender.selectedSegmentIndex);
    [self reloadBooksFromDatabase];
}

- (void)mediaScopeChipTapped:(UIButton *)sender {
    K93MediaScope nextScope = (K93MediaScope)sender.tag;
    if (nextScope == self.activeMediaScope) return;
    self.activeMediaScope = nextScope;
    [self updateChipAppearance];
    [self reloadBooksFromDatabase];
}

- (void)statusFilterTapped:(UIButton *)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Filter by Reading Status"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    NSArray<NSNumber *> *opts = @[
        @(K93StatusFilterAll),
        @(K93StatusFilterReading),
        @(K93StatusFilterUnread),
        @(K93StatusFilterFinished)
    ];
    for (NSNumber *n in opts) {
        K93StatusFilter f = (K93StatusFilter)n.integerValue;
        NSString *title = k93_titleForStatusFilter(f);
        if (f == self.activeStatusFilter) {
            title = [NSString stringWithFormat:@"%@ (Active)", title];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            weakSelf.activeStatusFilter = f;
            [weakSelf updateChipAppearance];
            [weakSelf reloadBooksFromDatabase];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = sender;
    sheet.popoverPresentationController.sourceRect = sender.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)groupSeriesToggled:(UIButton *)sender {
    (void)sender;
    self.groupSeriesEnabled = !self.groupSeriesEnabled;
    [self updateChipAppearance];
    [self reloadBooksFromDatabase];
}

- (void)promptNewCollection {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"New Collection"
                                                                   message:@"Create a custom collection to group books."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Collection name";
        tf.autocapitalizationType = UITextAutocapitalizationTypeWords;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Create" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        NSString *name = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:
                          [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length == 0) return;
        [[K93Database sharedDatabase] createCollectionWithName:name];
        [weakSelf reloadBooksFromDatabase];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentDetailSheetForEntry:(K93ShelfEntry *)entry {
    if (!entry) return;
    K93BookGroupDetailViewController *vc = [[K93BookGroupDetailViewController alloc] initWithEntry:entry
                                                                                             theme:self.currentTheme];
    __weak typeof(self) weakSelf = self;
    vc.onSelectBook = ^(K93Book *book) {
        [weakSelf openBook:book];
    };
    vc.onCollectionChanged = ^{
        [weakSelf reloadBooksFromDatabase];
    };
    vc.coverLoader = ^(K93Book *book, CGSize size, UIImageView *iv, BOOL (^validator)(NSString *path)) {
        [weakSelf loadCoverForBook:book targetSize:size intoView:iv pathValidator:validator];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)handleSelectionForEntry:(K93ShelfEntry *)entry {
    if (!entry) return;
    if (entry.kind == K93ShelfEntryKindBook) {
        [self openBook:entry.leadBook];
    } else {
        [self presentDetailSheetForEntry:entry];
    }
}

- (void)openBook:(K93Book *)book {
    if (!book) return;
    [self.searchBar resignFirstResponder];

    if (K93BookFormatIsAudiobook(book.format)) {
        [self presentAudiobookSheetForBook:book];
        return;
    }

    /* Tier 1 memory cleanup: flush Bookshelf cover LRU & SQLite memory before opening reader */
    [[K93MemoryCoordinator sharedCoordinator] notifyDidEnterReader];

    UIViewController *readerVC = nil;
    if (book.format == K93BookFormatPDF) {
        readerVC = [[K93PDFReaderViewController alloc] initWithBook:book];
    } else if (book.format == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
        readerVC = [[K93DjVuReaderViewController alloc] initWithBook:book];
#else
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"DjVu Unavailable"
                                                message:@"This build was compiled without libdjvulibre."
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
#endif
    } else if (book.format == K93BookFormatCBZ) {
        readerVC = [[K93CBZReaderViewController alloc] initWithBook:book];
    } else {
        readerVC = [[K93TextReaderViewController alloc] initWithBook:book];
    }
    [self.navigationController pushViewController:readerVC animated:YES];
}

#pragma mark - Long-Press Action Sheet, Collections, Status, Rename, Reset & Delete

- (void)showEntryActionSheet:(K93ShelfEntry *)entry sourceRect:(CGRect)sourceRect sourceView:(UIView *)sourceView {
    if (!entry) return;
    if (entry.kind == K93ShelfEntryKindBook) {
        [self showBookActionSheetForBook:entry.leadBook sourceRect:sourceRect sourceView:sourceView];
        return;
    }
    if (entry.kind == K93ShelfEntryKindCollection && entry.collectionId > 0) {
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:entry.title
                                                                       message:entry.subtitle
                                                                preferredStyle:UIAlertControllerStyleActionSheet];
        __weak typeof(self) weakSelf = self;
        [sheet addAction:[UIAlertAction actionWithTitle:@"Open Collection" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            [weakSelf presentDetailSheetForEntry:entry];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"Delete Collection" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            (void)a;
            [[K93Database sharedDatabase] deleteCollectionWithId:entry.collectionId];
            [weakSelf reloadBooksFromDatabase];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        sheet.popoverPresentationController.sourceView = sourceView;
        sheet.popoverPresentationController.sourceRect = sourceRect;
        [self presentViewController:sheet animated:YES completion:nil];
        return;
    }

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:entry.title
                                                                   message:entry.subtitle
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"View Volumes" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf presentDetailSheetForEntry:entry];
    }]];
    if (entry.leadBook != nil) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"Open Latest Volume" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            [weakSelf openBook:entry.leadBook];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = sourceView;
    sheet.popoverPresentationController.sourceRect = sourceRect;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showBookActionSheetForBook:(K93Book *)book sourceRect:(CGRect)sourceRect sourceView:(UIView *)sourceView {
    if (!book) return;
    BOOL isAudio = K93BookFormatIsAudiobook(book.format);
    NSString *fmt = K93BookFormatBadgeTitle(book.format);
    NSString *seriesLine = book.seriesName.length > 0
        ? [NSString stringWithFormat:@"Series: %@\n", book.seriesName]
        : @"";
    NSString *msg = [NSString stringWithFormat:@"%@%@ - %@ - %@\n%@ - %@",
                     seriesLine,
                     (book.author.length > 0 ? book.author : @"Unknown Author"),
                     fmt,
                     k93_formatFileSize(book.fileSize),
                     k93_statusLabelForReadingStatus(book.readingStatus),
                     k93_progressSummaryForBook(book)];

    UIAlertController *sheet =
        [UIAlertController alertControllerWithTitle:(book.title.length > 0 ? book.title : book.fileName)
                                            message:msg
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:(isAudio ? @"Listen to Audiobook" : @"Open Book")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf openBook:book];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Book Details" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf presentBookDetailsForBook:book];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Add to Collection..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf presentAddToCollectionForBook:book sourceRect:sourceRect sourceView:sourceView];
    }]];
    K93ReadingStatus nextStatus = (book.readingStatus == K93ReadingStatusFinished)
        ? K93ReadingStatusUnread : K93ReadingStatusFinished;
    NSString *statusAction = (nextStatus == K93ReadingStatusFinished) ? @"Mark as Finished" : @"Mark as Unread";
    [sheet addAction:[UIAlertAction actionWithTitle:statusAction style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [[K93LibraryManager sharedManager] updateReadingStatus:nextStatus forBook:book];
        [weakSelf reloadBooksFromDatabase];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Rename Display Title..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf promptRenameForBook:book fromPresenter:weakSelf];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:(isAudio ? @"Reset Listening Progress" : @"Reset Reading Progress")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf confirmResetProgressForBook:book fromPresenter:weakSelf];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:(isAudio ? @"Delete Audiobook" : @"Delete Book")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [weakSelf confirmDeleteForBook:book fromPresenter:weakSelf dismissDetailsOnDelete:NO];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    sheet.popoverPresentationController.sourceView = sourceView;
    sheet.popoverPresentationController.sourceRect = sourceRect;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentAddToCollectionForBook:(K93Book *)book sourceRect:(CGRect)sourceRect sourceView:(UIView *)sourceView {
    if (!book || book.bookId <= 0) return;
    K93Database *db = [K93Database sharedDatabase];
    NSArray<K93Collection *> *cols = [db allCollections];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Add to Collection"
                                                                   message:book.title
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    for (K93Collection *c in cols) {
        [sheet addAction:[UIAlertAction actionWithTitle:c.name style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            [db addBookId:book.bookId toCollectionId:c.collectionId];
            [weakSelf reloadBooksFromDatabase];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"+ Create New Collection..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"New Collection"
                                                                       message:@"Create a collection and add this book."
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"Collection name";
            tf.autocapitalizationType = UITextAutocapitalizationTypeWords;
        }];
        [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Add" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a2) {
            (void)a2;
            NSString *name = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:
                              [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (name.length == 0) return;
            K93Collection *created = [db createCollectionWithName:name];
            if (created) {
                [db addBookId:book.bookId toCollectionId:created.collectionId];
                [weakSelf reloadBooksFromDatabase];
            }
        }]];
        [weakSelf presentViewController:alert animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = sourceView;
    sheet.popoverPresentationController.sourceRect = sourceRect;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentBookDetailsForBook:(K93Book *)book {
    if (!book) return;
    K93BookDetailsViewController *details = [[K93BookDetailsViewController alloc] initWithBook:book
                                                                                    coverImage:nil
                                                                                         theme:self.currentTheme];
    details.delegate = self;
    self.presentedDetailsVC = details;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:details];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)promptRenameForBook:(K93Book *)book fromPresenter:(UIViewController *)presenter {
    if (!book || !presenter) return;
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Rename Display Title"
                                            message:@"Update the title displayed in your library (the underlying file is unchanged)."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Book Title";
        tf.text = book.title.length > 0 ? book.title : book.fileName;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.autocapitalizationType = UITextAutocapitalizationTypeWords;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        NSString *trimmed = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length == 0) return;
        [[K93LibraryManager sharedManager] renameBook:book toTitle:trimmed];
        [weakSelf reloadBooksFromDatabase];
        if (weakSelf.presentedDetailsVC && weakSelf.presentedDetailsVC.book.bookId == book.bookId) {
            K93Book *refreshed = [[K93Database sharedDatabase] bookForId:book.bookId];
            if (refreshed) {
                [weakSelf.presentedDetailsVC refreshWithBook:refreshed];
            }
        }
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)confirmResetProgressForBook:(K93Book *)book fromPresenter:(UIViewController *)presenter {
    if (!book || !presenter) return;
    NSString *title = book.title.length > 0 ? book.title : book.fileName;
    BOOL isAudio = K93BookFormatIsAudiobook(book.format);
    NSString *resetMsg = isAudio
        ? [NSString stringWithFormat:@"Reset \"%@\" back to 0:00 (0%%)?", title]
        : [NSString stringWithFormat:@"Reset \"%@\" back to Page 1 (0%%)? Bookmarks and highlights are kept.", title];
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:(isAudio ? @"Reset Listening Progress?" : @"Reset Reading Progress?")
                                            message:resetMsg
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Reset" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        K93AudiobookSession *session = [K93AudiobookSession sharedSession];
        if (session.hasActiveBook && [session.book.filePath isEqualToString:book.filePath]) {
            [session seekToSeconds:0.0 persist:NO];
        }
        [[K93LibraryManager sharedManager] resetProgressForBook:book];
        [weakSelf reloadBooksFromDatabase];
        if (weakSelf.presentedDetailsVC && weakSelf.presentedDetailsVC.book.bookId == book.bookId) {
            K93Book *refreshed = [[K93Database sharedDatabase] bookForId:book.bookId];
            if (refreshed) {
                [weakSelf.presentedDetailsVC refreshWithBook:refreshed];
            }
        }
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)confirmDeleteForBook:(K93Book *)book
               fromPresenter:(UIViewController *)presenter
      dismissDetailsOnDelete:(BOOL)dismissDetails {
    if (!book || !presenter) return;
    NSString *title = book.title.length > 0 ? book.title : book.fileName;
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Delete Book?"
                                            message:[NSString stringWithFormat:@"Permanently delete \"%@\" (%@) from this iPad? This cannot be undone.",
                                                     title, k93_formatFileSize(book.fileSize)]
                                     preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        K93AudiobookSession *session = [K93AudiobookSession sharedSession];
        if (session.hasActiveBook && [session.book.filePath isEqualToString:book.filePath]) {
            [session closeSession];
        }
        NSError *err = nil;
        [[K93LibraryManager sharedManager] deleteBook:book error:&err];
        [weakSelf reloadBooksFromDatabase];
        if (dismissDetails && weakSelf.presentedDetailsVC) {
            [weakSelf.presentedDetailsVC dismissViewControllerAnimated:YES completion:nil];
        }
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)handleGridLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [gr locationInView:self.collectionView];
    NSIndexPath *ip = [self.collectionView indexPathForItemAtPoint:pt];
    if (!ip || (NSUInteger)ip.item >= self.shelfEntries.count) return;
    UICollectionViewCell *cell = [self.collectionView cellForItemAtIndexPath:ip];
    [self showEntryActionSheet:self.shelfEntries[(NSUInteger)ip.item]
                    sourceRect:(cell ? cell.bounds : CGRectMake(pt.x, pt.y, 1.0, 1.0))
                    sourceView:(cell ?: self.collectionView)];
}

- (void)handleListLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [gr locationInView:self.tableView];
    NSIndexPath *ip = [self.tableView indexPathForRowAtPoint:pt];
    if (!ip || (NSUInteger)ip.row >= self.shelfEntries.count) return;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:ip];
    [self showEntryActionSheet:self.shelfEntries[(NSUInteger)ip.row]
                    sourceRect:(cell ? cell.bounds : CGRectMake(pt.x, pt.y, 1.0, 1.0))
                    sourceView:(cell ?: self.tableView)];
}

#pragma mark - K93BookDetailsViewControllerDelegate

- (void)bookDetails:(K93BookDetailsViewController *)vc didRequestOpenBook:(K93Book *)book {
    (void)vc;
    [self openBook:book];
}

- (void)bookDetails:(K93BookDetailsViewController *)vc didRequestRenameBook:(K93Book *)book {
    [self promptRenameForBook:book fromPresenter:vc];
}

- (void)bookDetails:(K93BookDetailsViewController *)vc didRequestResetProgressForBook:(K93Book *)book {
    [self confirmResetProgressForBook:book fromPresenter:vc];
}

- (void)bookDetails:(K93BookDetailsViewController *)vc didRequestDeleteBook:(K93Book *)book {
    [self confirmDeleteForBook:book fromPresenter:vc dismissDetailsOnDelete:YES];
}

#pragma mark - Wi-Fi Transfer, OPDS, KoSync & Diagnostics Modals

- (void)openWiFiTransferModal {
    UINavigationController *nav =
        [K93WiFiTransferViewController modalNavigationControllerWithServer:self.wifiServer
                                                                 themeMode:self.currentTheme.mode
                                                                  delegate:self];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)wifiTransferViewController:(K93WiFiTransferViewController *)controller
              serverDidChangeState:(K93WiFiServer *)server {
    (void)controller;
    self.wifiServer = server.isRunning ? server : nil;
    self.wifiItem.title = server.isRunning ? @"Center ON" : @"Center";
}

- (void)wifiTransferViewController:(K93WiFiTransferViewController *)controller
              didReceiveBookAtPath:(nullable NSString *)filePath {
    (void)controller;
    if (filePath.length > 0) {
        [[K93LibraryManager sharedManager] refreshBookAtPath:filePath];
    } else {
        [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:nil];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadBooksFromDatabase];
    });
}

- (void)wifiTransferViewControllerDidDismiss:(K93WiFiTransferViewController *)controller
                          serverStillRunning:(BOOL)stillRunning {
    self.wifiServer = stillRunning ? controller.wifiServer : nil;
    self.wifiItem.title = stillRunning ? @"Center ON" : @"Center";
}

- (void)openModulesSheet {
    K93ModulesViewController *modVC = [[K93ModulesViewController alloc] initWithTheme:self.currentTheme];
    __weak typeof(self) weakSelf = self;
    modVC.onModulesChanged = ^{
        [weakSelf rebuildNavigationBarButtons];
        [weakSelf rebuildFilterChips];
        [weakSelf reloadBooksFromDatabase];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:modVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openOPDSCatalogs {
    K93OPDSViewController *opds = [[K93OPDSViewController alloc] initWithCatalogListForThemeMode:self.currentTheme.mode];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:opds];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openDiagnosticsSheet {
    K93DiagnosticsViewController *diag = [[K93DiagnosticsViewController alloc] initWithTheme:self.currentTheme];
    __weak typeof(self) weakSelf = self;
    diag.onCachesCleared = ^{
        [weakSelf reloadBooksFromDatabase];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:diag];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openKoSyncSettings {
    K93KoSyncClient *sync = [K93KoSyncClient sharedClient];
    NSString *tlsInfo = [K93HTTPClient tlsBackendDescription];
    NSString *statusLine = sync.lastSyncStatusMessage.length > 0
        ? [NSString stringWithFormat:@"\nLast status: %@", sync.lastSyncStatusMessage]
        : @"";
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"KOReader Sync (kosync)"
                                            message:[NSString stringWithFormat:@"TLS: %@%@\nEnter your kosync server URL, username, and password.", tlsInfo, statusLine]
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"https://sync.koreader.rocks";
        tf.text = sync.serverURL;
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Username";
        tf.text = sync.username;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = sync.passwordMD5.length > 0 ? @"Password (unchanged if blank)" : @"Password";
        tf.secureTextEntry = YES;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [sync configureServerURL:alert.textFields[0].text
                        username:alert.textFields[1].text
                   plainPassword:alert.textFields[2].text];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save & Test" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        [sync configureServerURL:alert.textFields[0].text
                        username:alert.textFields[1].text
                   plainPassword:alert.textFields[2].text];
        [sync testConnectionWithCompletion:^(BOOL reachable, NSString *statusMessage) {
            UIAlertController *res =
                [UIAlertController alertControllerWithTitle:(reachable ? @"KoSync Connected" : @"KoSync Test Failed")
                                                    message:statusMessage ?: @""
                                             preferredStyle:UIAlertControllerStyleAlert];
            [res addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [weakSelf presentViewController:res animated:YES completion:nil];
        }];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UISearchBarDelegate

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    (void)searchBar;
    self.searchQuery = searchText ?: @"";
    [self reloadBooksFromDatabase];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

#pragma mark - UICollectionViewDataSource & Delegate (Grid)

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)collectionView;
    (void)section;
    return (NSInteger)self.shelfEntries.count;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
referenceSizeForHeaderInSection:(NSInteger)section {
    (void)collectionViewLayout;
    (void)section;
    if (![self shouldShowContinueReadingHero]) {
        return CGSizeZero;
    }
    return CGSizeMake(CGRectGetWidth(collectionView.bounds), kK93ContinueStripHeight);
}

- (UICollectionReusableView *)collectionView:(UICollectionView *)collectionView
           viewForSupplementaryElementOfKind:(NSString *)kind
                                 atIndexPath:(NSIndexPath *)indexPath {
    K93ContinueReadingHeaderView *header =
        [collectionView dequeueReusableSupplementaryViewOfKind:kind
                                           withReuseIdentifier:@"ContinueReadingHeader"
                                                  forIndexPath:indexPath];
    header.backgroundColor = self.currentTheme.libraryBackgroundColor;
    if (self.continueReadingBook) {
        __weak typeof(self) weakSelf = self;
        header.heroView.onResumeTapped = ^{
            [weakSelf openBook:weakSelf.continueReadingBook];
        };
        header.heroView.onRecentTapped = ^(NSInteger idx) {
            if (idx >= 0 && (NSUInteger)idx < weakSelf.recentQuickSwitchBooks.count) {
                [weakSelf openBook:weakSelf.recentQuickSwitchBooks[(NSUInteger)idx]];
            }
        };
        [self configureHeroView:header.heroView];
    }
    return header;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    K93BookGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"BookGridCell"
                                                                      forIndexPath:indexPath];
    K93ShelfEntry *entry = self.shelfEntries[(NSUInteger)indexPath.item];
    K93Book *lead = entry.leadBook;
    cell.representedPath = lead.filePath ?: @"";
    cell.isSeriesStack = (entry.kind != K93ShelfEntryKindBook);
    [cell applyTheme:self.currentTheme];

    cell.titleLabel.text = entry.title;
    cell.authorLabel.text = entry.subtitle;
    cell.formatPill.text = entry.badgeText;
    if (entry.kind == K93ShelfEntryKindBook && lead != nil) {
        cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:lead.format];
    } else {
        cell.formatPill.backgroundColor = self.currentTheme.accentColor;
    }
    cell.progressValue = entry.progress;
    cell.percentLabel.text = [NSString stringWithFormat:@"%.0f%%", entry.progress * 100.0];
    [cell setNeedsLayout];

    if (lead != nil) {
        __weak K93BookGridCell *weakCell = cell;
        [self loadCoverForBook:lead
                    targetSize:CGSizeMake(168.0, 252.0)
                      intoView:cell.coverView
                 pathValidator:^BOOL(NSString *path) {
                     return [weakCell.representedPath isEqualToString:path];
                 }];
    } else {
        cell.coverView.image = nil;
    }

    return cell;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)collectionViewLayout;
    (void)indexPath;
    CGFloat w = CGRectGetWidth(collectionView.bounds);
    NSInteger cols = (w >= 920.0) ? 5 : ((w >= 680.0) ? 4 : ((w >= 460.0) ? 3 : 2));
    CGFloat pad = 18.0 * 2.0 + 18.0 * (cols - 1);
    CGFloat cellW = floor((w - pad) / (CGFloat)cols);
    cellW = MAX(118.0, cellW);
    CGFloat cellH = floor(cellW * 1.5) + 64.0;
    return CGSizeMake(cellW, cellH);
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)collectionView;
    if ((NSUInteger)indexPath.item < self.shelfEntries.count) {
        [self handleSelectionForEntry:self.shelfEntries[(NSUInteger)indexPath.item]];
    }
}

#pragma mark - UITableViewDataSource & Delegate (List)

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.shelfEntries.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93BookListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"BookListCell"
                                                            forIndexPath:indexPath];
    K93ShelfEntry *entry = self.shelfEntries[(NSUInteger)indexPath.row];
    K93Book *lead = entry.leadBook;
    cell.representedPath = lead.filePath ?: @"";
    cell.isSeriesStack = (entry.kind != K93ShelfEntryKindBook);
    [cell applyTheme:self.currentTheme];

    cell.titleLabel.text = entry.title;
    if (entry.kind == K93ShelfEntryKindBook && lead != nil) {
        NSString *metaDetail = (K93BookFormatIsAudiobook(lead.format) && lead.durationSeconds > 1.0)
            ? K93FormatDurationSeconds(lead.durationSeconds)
            : k93_formatFileSize(lead.fileSize);
        cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ - %@ - %@",
                                   (lead.author.length > 0 ? lead.author : @"Unknown Author"),
                                   k93_statusLabelForReadingStatus(lead.readingStatus),
                                   metaDetail];
        cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:lead.format];
    } else {
        cell.subtitleLabel.text = entry.subtitle;
        cell.formatPill.backgroundColor = self.currentTheme.accentColor;
    }
    cell.formatPill.text = entry.badgeText;
    cell.progressValue = entry.progress;
    cell.progressLabel.text = [NSString stringWithFormat:@"%.0f%%", entry.progress * 100.0];
    [cell setNeedsLayout];

    if (lead != nil) {
        __weak K93BookListCell *weakCell = cell;
        [self loadCoverForBook:lead
                    targetSize:CGSizeMake(48.0, 72.0)
                      intoView:cell.thumbView
                 pathValidator:^BOOL(NSString *path) {
                     return [weakCell.representedPath isEqualToString:path];
                 }];
    } else {
        cell.thumbView.image = nil;
    }

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row < self.shelfEntries.count) {
        [self handleSelectionForEntry:self.shelfEntries[(NSUInteger)indexPath.row]];
    }
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if ((NSUInteger)indexPath.row >= self.shelfEntries.count) return NO;
    K93ShelfEntry *entry = self.shelfEntries[(NSUInteger)indexPath.row];
    return (entry.kind == K93ShelfEntryKindBook || entry.kind == K93ShelfEntryKindCollection);
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (editingStyle == UITableViewCellEditingStyleDelete && (NSUInteger)indexPath.row < self.shelfEntries.count) {
        K93ShelfEntry *entry = self.shelfEntries[(NSUInteger)indexPath.row];
        if (entry.kind == K93ShelfEntryKindBook && entry.leadBook != nil) {
            [self confirmDeleteForBook:entry.leadBook fromPresenter:self dismissDetailsOnDelete:NO];
        } else if (entry.kind == K93ShelfEntryKindCollection && entry.collectionId > 0) {
            [[K93Database sharedDatabase] deleteCollectionWithId:entry.collectionId];
            [self reloadBooksFromDatabase];
        }
    }
}

@end
