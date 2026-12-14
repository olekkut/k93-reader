#import "K93LibraryViewController.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93BookCoverGenerator.h"
#import "K93BookDetailsViewController.h"
#import "K93DiagnosticsViewController.h"
#import "K93ModulesViewController.h"
#import "K93ModuleRegistry.h"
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

typedef NS_ENUM(NSInteger, K93LibraryFilter) {
    K93LibraryFilterAll    = 0,
    K93LibraryFilterPDF    = 1,
    K93LibraryFilterDjVu   = 2,
    K93LibraryFilterEPUB   = 3,
    K93LibraryFilterFB2    = 4,
    K93LibraryFilterMOBI   = 5,
    K93LibraryFilterRTF    = 6,
    K93LibraryFilterCBZ    = 7,
    K93LibraryFilterWebDoc = 8,
    K93LibraryFilterAudio  = 9
};

static NSString *k93_titleForFilter(K93LibraryFilter filter) {
    switch (filter) {
        case K93LibraryFilterAll:    return @"All";
        case K93LibraryFilterPDF:    return @"PDF";
        case K93LibraryFilterDjVu:   return @"DjVu";
        case K93LibraryFilterEPUB:   return @"EPUB";
        case K93LibraryFilterFB2:    return @"FB2";
        case K93LibraryFilterMOBI:   return @"MOBI";
        case K93LibraryFilterRTF:    return @"RTF";
        case K93LibraryFilterCBZ:    return @"CBZ";
        case K93LibraryFilterWebDoc: return @"Web/Doc";
        case K93LibraryFilterAudio:  return @"AUDIO";
    }
    return @"All";
}

static BOOL k93_isFilterEnabledInRegistry(K93LibraryFilter filter, K93ModuleRegistry *reg) {
    switch (filter) {
        case K93LibraryFilterAll:    return YES;
        case K93LibraryFilterPDF:    return [reg isModuleEnabled:K93ModuleIdPDF];
        case K93LibraryFilterDjVu:   return [reg isModuleEnabled:K93ModuleIdDjVu];
        case K93LibraryFilterEPUB:   return [reg isModuleEnabled:K93ModuleIdEPUB];
        case K93LibraryFilterFB2:    return [reg isModuleEnabled:K93ModuleIdFB2];
        case K93LibraryFilterMOBI:   return [reg isModuleEnabled:K93ModuleIdMOBI];
        case K93LibraryFilterRTF:    return [reg isModuleEnabled:K93ModuleIdRTF];
        case K93LibraryFilterCBZ:    return [reg isModuleEnabled:K93ModuleIdCBZ];
        case K93LibraryFilterWebDoc:
            return ([reg isModuleEnabled:K93ModuleIdHTML] ||
                    [reg isModuleEnabled:K93ModuleIdDOCX] ||
                    [reg isModuleEnabled:K93ModuleIdMarkdownTxt]);
        case K93LibraryFilterAudio:  return [reg isModuleEnabled:K93ModuleIdAudiobook];
    }
    return YES;
}

static NSArray<NSNumber *> *k93_enabledLibraryFilters(K93ModuleRegistry *reg) {
    NSArray<NSNumber *> *all = @[
        @(K93LibraryFilterAll),
        @(K93LibraryFilterAudio),
        @(K93LibraryFilterPDF),
        @(K93LibraryFilterDjVu),
        @(K93LibraryFilterEPUB),
        @(K93LibraryFilterFB2),
        @(K93LibraryFilterMOBI),
        @(K93LibraryFilterRTF),
        @(K93LibraryFilterCBZ),
        @(K93LibraryFilterWebDoc)
    ];
    NSMutableArray<NSNumber *> *enabled = [NSMutableArray arrayWithCapacity:all.count];
    for (NSNumber *n in all) {
        if (k93_isFilterEnabledInRegistry((K93LibraryFilter)n.integerValue, reg)) {
            [enabled addObject:n];
        }
    }
    return enabled;
}

static BOOL k93_bookMatchesFilter(K93Book *book, K93LibraryFilter filter) {
    if (!book) return NO;
    switch (filter) {
        case K93LibraryFilterAll:    return YES;
        case K93LibraryFilterPDF:    return (book.format == K93BookFormatPDF);
        case K93LibraryFilterDjVu:   return (book.format == K93BookFormatDjVu);
        case K93LibraryFilterEPUB:   return (book.format == K93BookFormatEPUB);
        case K93LibraryFilterFB2:    return (book.format == K93BookFormatFB2);
        case K93LibraryFilterMOBI:   return (book.format == K93BookFormatMOBI);
        case K93LibraryFilterRTF:    return (book.format == K93BookFormatRTF);
        case K93LibraryFilterCBZ:    return (book.format == K93BookFormatCBZ);
        case K93LibraryFilterWebDoc:
            return (book.format == K93BookFormatTXT ||
                    book.format == K93BookFormatMD ||
                    book.format == K93BookFormatHTML ||
                    book.format == K93BookFormatDOCX);
        case K93LibraryFilterAudio:
            return K93BookFormatIsAudiobook(book.format);
    }
    return YES;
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
        /* Sun icon (tap to switch to Light) */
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
        /* Crescent moon icon (tap to switch to Night) */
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

        _topHairline = [[UIView alloc] initWithFrame:CGRectZero];
        [self addSubview:_topHairline];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        [self addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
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
        [_bodyControl addSubview:_titleLabel];

        _metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _metaLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:11.5] ?: [UIFont systemFontOfSize:11.5];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.userInteractionEnabled = NO;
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

- (void)handleBodyTap {
    if (self.onBodyTapped) self.onBodyTapped();
}

- (void)handleSkipBackTap {
    if (self.onSkipBackTapped) self.onSkipBackTapped();
}

- (void)handlePlayPauseTap {
    if (self.onPlayPauseTapped) self.onPlayPauseTapped();
}

- (void)handleCloseTap {
    if (self.onCloseTapped) self.onCloseTapped();
}

- (void)applyTheme:(K93Theme *)theme {
    self.backgroundColor = theme.elevatedSurface95Color;
    self.topHairline.backgroundColor = theme.hairlineColor;
    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;
    self.coverView.layer.borderColor = theme.hairlineColor.CGColor;
    self.coverView.backgroundColor = theme.canvasColor;
    self.titleLabel.textColor = theme.inkColor;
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

    /* Right action buttons: >= 44x44pt touch targets */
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

    /* Tappable body: 36x36pt cover + title + chapter remaining & speed */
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

@interface K93ContinueReadingView : UIView
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIView *coverShadowView;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) UILabel *eyebrowLabel;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *progressInfoLabel;
@property (nonatomic, strong) UIButton *resumeButton;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, copy, nullable) NSString *representedPath;
@property (nonatomic, copy, nullable) void (^onResumeTapped)(void);
- (void)configureWithBook:(K93Book *)book theme:(K93Theme *)theme;
@end

@implementation K93ContinueReadingView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;

        /* Flat 1px architectural card (zero drop shadow, zero offscreen FBO mask) */
        _cardView = [[UIView alloc] initWithFrame:CGRectZero];
        _cardView.opaque = YES;
        _cardView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        [self addSubview:_cardView];

        UITapGestureRecognizer *cardTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleResumeTap)];
        [_cardView addGestureRecognizer:cardTap];

        _coverShadowView = [[UIView alloc] initWithFrame:CGRectZero];
        _coverShadowView.opaque = YES;
        [_cardView addSubview:_coverShadowView];

        _coverImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverImageView.contentMode = UIViewContentModeScaleAspectFill;
        _coverImageView.clipsToBounds = YES; /* 0px cornerRadius = hardware scissor, zero FBO pass */
        _coverImageView.opaque = YES;
        _coverImageView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        [_coverShadowView addSubview:_coverImageView];

        _eyebrowLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _eyebrowLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:10.5] ?: [UIFont boldSystemFontOfSize:10.5];
        _eyebrowLabel.text = @"CONTINUE READING";
        _eyebrowLabel.opaque = YES;
        [_cardView addSubview:_eyebrowLabel];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont boldSystemFontOfSize:9.5];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.opaque = YES;
        [_cardView addSubview:_formatPill];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"Georgia-Bold" size:18.0] ?: [UIFont boldSystemFontOfSize:18.0];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        [_cardView addSubview:_titleLabel];

        _authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _authorLabel.font = [UIFont systemFontOfSize:13.5];
        _authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _authorLabel.opaque = YES;
        [_cardView addSubview:_authorLabel];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.opaque = YES;
        [_cardView addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.opaque = YES;
        [_progressTrack addSubview:_progressFill];

        _progressInfoLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _progressInfoLabel.font = [UIFont systemFontOfSize:12.0];
        _progressInfoLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _progressInfoLabel.opaque = YES;
        [_cardView addSubview:_progressInfoLabel];

        _resumeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _resumeButton.titleLabel.font = [UIFont boldSystemFontOfSize:14.0];
        [_resumeButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _resumeButton.layer.cornerRadius = 4.0; /* clipsToBounds=NO => no offscreen pass */
        [_resumeButton addTarget:self action:@selector(handleResumeTap) forControlEvents:UIControlEventTouchUpInside];
        [_cardView addSubview:_resumeButton];
    }
    return self;
}

- (void)handleResumeTap {
    if (self.onResumeTapped) {
        self.onResumeTapped();
    }
}

- (void)configureWithBook:(K93Book *)book theme:(K93Theme *)theme {
    if (!book || !theme) return;
    self.representedPath = book.filePath;
    self.progressValue = MAX(0.0, MIN(1.0, book.progress));

    self.backgroundColor = theme.libraryBackgroundColor;
    self.cardView.backgroundColor = theme.libraryCardColor;
    self.cardView.layer.borderColor = theme.borderColor.CGColor;

    self.coverShadowView.backgroundColor = theme.libraryCardColor;
    self.coverImageView.layer.borderColor = theme.borderColor.CGColor;
    self.coverImageView.backgroundColor = theme.libraryChipBackgroundColor;
    self.eyebrowLabel.backgroundColor = theme.libraryCardColor;
    self.titleLabel.backgroundColor = theme.libraryCardColor;
    self.authorLabel.backgroundColor = theme.libraryCardColor;
    self.progressInfoLabel.backgroundColor = theme.libraryCardColor;

    BOOL isAudio = K93BookFormatIsAudiobook(book.format);
    BOOL hasStarted = (book.lastOpened > 0.0 || book.progress > 0.0 || book.lastPositionSeconds > 0.5);
    if (isAudio) {
        self.eyebrowLabel.text = hasStarted ? @"CONTINUE LISTENING" : @"READY TO LISTEN";
    } else {
        self.eyebrowLabel.text = hasStarted ? @"CONTINUE READING" : @"READY TO READ";
    }
    self.eyebrowLabel.textColor = theme.accentColor;

    self.formatPill.text = K93BookFormatCategoryBadgeTitle(book.format);
    self.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:book.format];

    self.titleLabel.text = book.title.length > 0 ? book.title : book.fileName;
    self.titleLabel.textColor = theme.textColor;

    self.authorLabel.text = book.author.length > 0 ? book.author : k93_formatFileSize(book.fileSize);
    self.authorLabel.textColor = theme.secondaryTextColor;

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

    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    if (w < 40.0 || h < 40.0) return;

    CGFloat sideInset = 16.0;
    CGRect cardRect = CGRectMake(sideInset, 12.0, w - sideInset * 2.0, h - 18.0);
    self.cardView.frame = cardRect;

    CGFloat cw = CGRectGetWidth(cardRect);
    CGFloat ch = CGRectGetHeight(cardRect);

    /* Crisp 2:3 cover thumbnail inside hero card */
    CGFloat coverH = MAX(72.0, ch - 28.0);
    CGFloat coverW = floor(coverH * (2.0 / 3.0));
    self.coverShadowView.frame = CGRectMake(16.0, floor((ch - coverH) * 0.5), coverW, coverH);
    self.coverImageView.frame = self.coverShadowView.bounds;

    CGFloat textX = CGRectGetMaxX(self.coverShadowView.frame) + 18.0;
    BOOL wide = (cw >= 520.0);
    CGFloat btnW = wide ? 116.0 : 92.0;
    CGFloat btnH = 36.0;
    CGFloat rightEdge = cw - 18.0;

    self.resumeButton.frame = CGRectMake(rightEdge - btnW, floor((ch - btnH) * 0.5), btnW, btnH);

    CGFloat contentW = MAX(100.0, CGRectGetMinX(self.resumeButton.frame) - textX - 16.0);
    CGFloat topY = 14.0;

    self.eyebrowLabel.frame = CGRectMake(textX, topY, 146.0, 15.0);
    self.formatPill.frame = CGRectMake(textX + 148.0, topY - 1.0, 50.0, 17.0);

    self.titleLabel.frame = CGRectMake(textX, topY + 20.0, contentW, 44.0);
    self.authorLabel.frame = CGRectMake(textX, topY + 65.0, contentW, 18.0);

    CGFloat barY = ch - 34.0;
    CGFloat barW = MIN(contentW, 340.0);
    self.progressTrack.frame = CGRectMake(textX, barY, barW, 5.0);
    CGFloat fillW = (self.progressValue > 0.0) ? MAX(4.0, barW * (CGFloat)self.progressValue) : 0.0;
    self.progressFill.frame = CGRectMake(0.0, 0.0, MIN(barW, fillW), 5.0);

    self.progressInfoLabel.frame = CGRectMake(textX, barY + 9.0, contentW, 16.0);
}

@end

@interface K93ContinueReadingHeaderView : UICollectionReusableView
@property (nonatomic, strong) K93ContinueReadingView *heroView;
@end

@implementation K93ContinueReadingHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _heroView = [[K93ContinueReadingView alloc] initWithFrame:self.bounds];
        _heroView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_heroView];
    }
    return self;
}

@end

#pragma mark - Modern 2:3 Grid Card Cell (Zero Scroll Jank)

@interface K93BookGridCell : UICollectionViewCell
@property (nonatomic, strong) UIView *coverShadowView;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *percentLabel;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, copy) NSString *representedPath;
- (void)applyTheme:(K93Theme *)theme;
@end

@implementation K93BookGridCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        self.contentView.opaque = YES;

        /* Flat 1px architectural cover frame (zero drop shadow, zero offscreen FBO mask) */
        _coverShadowView = [[UIView alloc] initWithFrame:CGRectZero];
        _coverShadowView.opaque = YES;
        [self.contentView addSubview:_coverShadowView];

        _coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES; /* 0px cornerRadius = hardware scissor, zero FBO pass */
        _coverView.opaque = YES;
        _coverView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        [_coverShadowView addSubview:_coverView];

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
    self.coverShadowView.backgroundColor = bg;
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
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);
    CGFloat coverH = floor(w * 1.5); /* Exact 2:3 book cover proportions */
    if (coverH > h - 56.0) {
        coverH = MAX(60.0, h - 56.0);
    }

    self.coverShadowView.frame = CGRectMake(0.0, 0.0, w, coverH);
    self.coverView.frame = self.coverShadowView.bounds;

    self.formatPill.frame = CGRectMake(w - 46.0, 6.0, 40.0, 17.0);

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

#pragma mark - Clean List Row Cell

@interface K93BookListCell : UITableViewCell
@property (nonatomic, strong) UIView *thumbShadowView;
@property (nonatomic, strong) UIImageView *thumbView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, assign) double progressValue;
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

        _thumbShadowView = [[UIView alloc] initWithFrame:CGRectZero];
        _thumbShadowView.opaque = YES;
        [self.contentView addSubview:_thumbShadowView];

        _thumbView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _thumbView.contentMode = UIViewContentModeScaleAspectFill;
        _thumbView.clipsToBounds = YES; /* 0px cornerRadius = hardware scissor, zero FBO pass */
        _thumbView.opaque = YES;
        _thumbView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        [_thumbShadowView addSubview:_thumbView];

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
    self.thumbShadowView.backgroundColor = bg;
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
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.contentView.bounds);
    CGFloat h = CGRectGetHeight(self.contentView.bounds);

    /* Exact 2:3 list cover thumbnail */
    CGFloat thumbH = h - 18.0;
    CGFloat thumbW = floor(thumbH * (2.0 / 3.0));
    self.thumbShadowView.frame = CGRectMake(16.0, 9.0, thumbW, thumbH);
    self.thumbView.frame = self.thumbShadowView.bounds;

    CGFloat textX = CGRectGetMaxX(self.thumbShadowView.frame) + 14.0;
    CGFloat rightEdge = w - 16.0;

    self.formatPill.frame = CGRectMake(rightEdge - 48.0, 14.0, 48.0, 18.0);
    self.progressLabel.frame = CGRectMake(rightEdge - 56.0, h - 25.0, 56.0, 15.0);

    CGFloat titleW = MAX(80.0, rightEdge - textX - 58.0);
    self.titleLabel.frame = CGRectMake(textX, 12.0, titleW, 21.0);
    self.subtitleLabel.frame = CGRectMake(textX, 35.0, titleW, 18.0);

    CGFloat barW = MAX(80.0, rightEdge - textX - 66.0);
    self.progressTrack.frame = CGRectMake(textX, h - 18.0, barW, 2.0);
    CGFloat clamped = (CGFloat)MAX(0.0, MIN(1.0, self.progressValue));
    CGFloat fillW = (clamped > 0.0) ? MAX(2.0, floor(barW * clamped)) : 0.0;
    self.progressFill.frame = CGRectMake(0.0, 0.0, MIN(barW, fillW), 2.0);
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
@property (nonatomic, strong, nullable) K93Book *continueReadingBook;
@property (nonatomic, assign) K93SortOrder sortOrder;
@property (nonatomic, assign) K93LibraryFilter activeFilter;
@property (nonatomic, copy) NSString *searchQuery;
@property (nonatomic, assign) BOOL isGridMode;
@property (nonatomic, assign) CGFloat lastLayoutWidth;
@property (nonatomic, strong) K93Theme *currentTheme;

@property (nonatomic, strong) UIView *controlsBar;
@property (nonatomic, strong) UIView *controlsDivider;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UISegmentedControl *sortControl;
@property (nonatomic, strong) UIScrollView *chipsScrollView;
@property (nonatomic, strong) NSArray<UIButton *> *chipButtons;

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
        _sortOrder = K93SortOrderRecent;
        _activeFilter = K93LibraryFilterAll;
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

    /* Top Search + Sort + Horizontal Format Filter Chips bar */
    self.controlsBar = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.controlsBar];

    self.controlsDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.controlsBar addSubview:self.controlsDivider];

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    self.searchBar.placeholder = @"Search title, author, filename...";
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.delegate = self;
    [self.controlsBar addSubview:self.searchBar];

    self.sortControl = [[UISegmentedControl alloc] initWithItems:@[@"Recent", @"Title", @"Author", @"Size"]];
    self.sortControl.selectedSegmentIndex = 0;
    [self.sortControl addTarget:self action:@selector(sortChanged:) forControlEvents:UIControlEventValueChanged];
    [self.controlsBar addSubview:self.sortControl];

    self.chipsScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.chipsScrollView.showsHorizontalScrollIndicator = NO;
    self.chipsScrollView.showsVerticalScrollIndicator = NO;
    self.chipsScrollView.alwaysBounceHorizontal = YES;
    [self.controlsBar addSubview:self.chipsScrollView];

    [self rebuildFilterChips];

    /* Grid View (UICollectionView with Continue Reading section header) */
    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.minimumInteritemSpacing = 18.0;
    flow.minimumLineSpacing = 22.0;
    flow.sectionInset = UIEdgeInsetsMake(16.0, 18.0, 26.0, 18.0);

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

    /* List View (UITableView with Continue Reading tableHeaderView) */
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

    self.tableHeroView = [[K93ContinueReadingView alloc] initWithFrame:CGRectMake(0.0, 0.0, 768.0, 152.0)];
    __weak typeof(self) weakSelf = self;
    self.tableHeroView.onResumeTapped = ^{
        [weakSelf openBook:weakSelf.continueReadingBook];
    };

    /* Empty state label */
    self.emptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.font = [UIFont systemFontOfSize:15.5];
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
    CGFloat topRowH = wide ? 50.0 : 88.0;
    CGFloat chipsH = 40.0;
    CGFloat barH = topRowH + chipsH;
    self.controlsBar.frame = CGRectMake(0.0, topY, w, barH);
    CGFloat hairline = 1.0 / [UIScreen mainScreen].scale;
    self.controlsDivider.frame = CGRectMake(0.0, barH - hairline, w, hairline);

    if (wide) {
        CGFloat sortW = 304.0;
        self.searchBar.frame = CGRectMake(10.0, 3.0, w - sortW - 32.0, 44.0);
        self.sortControl.frame = CGRectMake(w - sortW - 16.0, 10.0, sortW, 30.0);
    } else {
        self.searchBar.frame = CGRectMake(8.0, 2.0, w - 16.0, 44.0);
        self.sortControl.frame = CGRectMake(14.0, 50.0, w - 28.0, 30.0);
    }

    self.chipsScrollView.frame = CGRectMake(0.0, topRowH, w, chipsH);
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

- (void)rebuildFilterChips {
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    NSArray<NSNumber *> *enabledFilters = k93_enabledLibraryFilters(reg);

    if (!k93_isFilterEnabledInRegistry(self.activeFilter, reg)) {
        self.activeFilter = K93LibraryFilterAll;
    }

    for (UIButton *oldBtn in self.chipButtons) {
        [oldBtn removeFromSuperview];
    }

    NSMutableArray<UIButton *> *buttons = [NSMutableArray arrayWithCapacity:enabledFilters.count];
    for (NSNumber *filterNum in enabledFilters) {
        K93LibraryFilter f = (K93LibraryFilter)filterNum.integerValue;
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = (NSInteger)f;
        [btn setTitle:k93_titleForFilter(f) forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:12.5] ?: [UIFont boldSystemFontOfSize:12.5];
        btn.layer.cornerRadius = 4.0;
        btn.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
        btn.clipsToBounds = NO;
        [btn addTarget:self action:@selector(filterChipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.chipsScrollView addSubview:btn];
        [buttons addObject:btn];
    }
    self.chipButtons = buttons;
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
    for (UIButton *btn in self.chipButtons) {
        NSString *title = [btn titleForState:UIControlStateNormal] ?: @"";
        CGSize textSize = [title sizeWithAttributes:@{ NSFontAttributeName: btn.titleLabel.font }];
        CGFloat chipW = ceil(textSize.width) + 26.0;
        btn.frame = CGRectMake(x, y, chipW, chipH);
        x += chipW + 8.0;
    }
    self.chipsScrollView.contentSize = CGSizeMake(x + 8.0, CGRectGetHeight(self.chipsScrollView.bounds));
}

#pragma mark - Theme Styling

- (void)applyTheme:(K93Theme *)theme {
    self.currentTheme = theme ?: [K93Theme currentGlobalTheme];

    self.view.backgroundColor = self.currentTheme.libraryBackgroundColor;
    self.controlsBar.backgroundColor = self.currentTheme.libraryBackgroundColor;
    self.controlsDivider.backgroundColor = self.currentTheme.borderColor;
    self.collectionView.backgroundColor = self.currentTheme.libraryBackgroundColor;
    self.tableView.backgroundColor = self.currentTheme.libraryBackgroundColor;
    self.tableView.separatorColor = self.currentTheme.borderColor;
    self.emptyLabel.textColor = self.currentTheme.secondaryTextColor;

    /* Navigation bar appearance */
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

- (void)updateChipAppearance {
    for (UIButton *btn in self.chipButtons) {
        BOOL selected = (btn.tag == (NSInteger)self.activeFilter);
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

#pragma mark - Data Loading & Filtering

- (void)reloadLibraryFromDisk {
    __weak typeof(self) weakSelf = self;
    [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:^(NSArray<K93Book *> *books) {
        (void)books;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf reloadBooksFromDatabase];
        });
    }];
}

- (void)reloadBooksFromDatabase {
    K93LibraryManager *mgr = [K93LibraryManager sharedManager];
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];

    /* Unfiltered recent list (filtered by enabled format modules) to power Continue Reading/Listening banner */
    NSArray<K93Book *> *rawRecent = [mgr booksSortedBy:K93SortOrderRecent searchQuery:@""] ?: @[];
    NSMutableArray<K93Book *> *recentAll = [NSMutableArray arrayWithCapacity:rawRecent.count];
    for (K93Book *b in rawRecent) {
        if ([reg isBookFormatEnabled:b.format]) {
            [recentAll addObject:b];
        }
    }
    self.allBooks = recentAll;

    /* Pick most recently opened book (fallback to newest book so hero banner is ready immediately) */
    K93Book *hero = nil;
    for (K93Book *b in recentAll) {
        if (b.lastOpened > 0.0) {
            if (!hero || b.lastOpened > hero.lastOpened) {
                hero = b;
            }
        }
    }
    if (!hero && recentAll.count > 0) {
        hero = recentAll.firstObject;
    }
    self.continueReadingBook = hero;

    /* Sorted + search-filtered list, then enabled module & format chip filter */
    NSArray<K93Book *> *queried = [mgr booksSortedBy:self.sortOrder searchQuery:self.searchQuery] ?: @[];
    NSMutableArray<K93Book *> *matched = [NSMutableArray arrayWithCapacity:queried.count];
    for (K93Book *b in queried) {
        if (![reg isBookFormatEnabled:b.format]) continue;
        if (self.activeFilter == K93LibraryFilterAll || k93_bookMatchesFilter(b, self.activeFilter)) {
            [matched addObject:b];
        }
    }
    self.filteredBooks = matched;

    if (self.filteredBooks.count == 0) {
        if (self.allBooks.count == 0) {
            self.emptyLabel.text = @"Your library is empty.\nTap Center or OPDS above to add EPUB, PDF, DjVu, FB2, MOBI, RTF, CBZ, DOCX, HTML, MD, TXT, or M4B/MP3 audiobooks.";
        } else if (self.searchQuery.length > 0) {
            self.emptyLabel.text = [NSString stringWithFormat:@"No books match \"%@\".", self.searchQuery];
        } else {
            NSString *chipName = k93_titleForFilter(self.activeFilter);
            self.emptyLabel.text = [NSString stringWithFormat:@"No %@ items in your library.", chipName];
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
            self.searchQuery.length == 0 &&
            self.activeFilter == K93LibraryFilterAll);
}

- (void)updateHeroBannerContent {
    if (![self shouldShowContinueReadingHero] || !self.continueReadingBook) return;
    K93Book *hero = self.continueReadingBook;
    [self.tableHeroView configureWithBook:hero theme:self.currentTheme];
    __weak typeof(self) weakSelf = self;
    [self loadCoverForBook:hero
                targetSize:CGSizeMake(160.0, 240.0)
                   intoView:self.tableHeroView.coverImageView
             pathValidator:^BOOL(NSString *path) {
                 return [weakSelf.tableHeroView.representedPath isEqualToString:path];
             }];
}

- (void)updateTableHeroHeaderForWidth:(CGFloat)width {
    if ([self shouldShowContinueReadingHero]) {
        CGFloat w = MAX(320.0, width);
        self.tableHeroView.frame = CGRectMake(0.0, 0.0, w, 152.0);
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

    /* Fast path 1: synchronous RAM hit for embedded book cover (zero flash, zero dispatch) */
    UIImage *cachedEmbedded = [mgr cachedCoverImageForBook:book];
    if (cachedEmbedded) {
        imageView.image = cachedEmbedded;
        return;
    }

    /* Fast path 2: synchronous RAM hit for exact 1x generated typographic cover */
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

        /* Coverless book: generate & cache exact-pixel typographic cover off main thread */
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

- (void)sortChanged:(UISegmentedControl *)sender {
    self.sortOrder = k93_sortOrderForSegmentIndex(sender.selectedSegmentIndex);
    [self reloadBooksFromDatabase];
}

- (void)filterChipTapped:(UIButton *)sender {
    K93LibraryFilter nextFilter = (K93LibraryFilter)sender.tag;
    if (nextFilter == self.activeFilter) return;
    self.activeFilter = nextFilter;
    [self updateChipAppearance];
    [self reloadBooksFromDatabase];
}

- (void)openBook:(K93Book *)book {
    if (!book) return;
    [self.searchBar resignFirstResponder];

    UIViewController *readerVC = nil;
    if (K93BookFormatIsAudiobook(book.format)) {
        [self presentAudiobookSheetForBook:book];
        return;
    } else if (book.format == K93BookFormatPDF) {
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

#pragma mark - Long-Press Action Sheet, Rename, Reset Progress, Details & Delete

- (void)showBookActionSheetForBook:(K93Book *)book sourceRect:(CGRect)sourceRect sourceView:(UIView *)sourceView {
    if (!book) return;
    BOOL isAudio = K93BookFormatIsAudiobook(book.format);
    NSString *fmt = K93BookFormatBadgeTitle(book.format);
    NSString *msg = [NSString stringWithFormat:@"%@ - %@ - %@\n%@",
                     (book.author.length > 0 ? book.author : @"Unknown Author"),
                     fmt,
                     k93_formatFileSize(book.fileSize),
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
    if (!ip || (NSUInteger)ip.item >= self.filteredBooks.count) return;
    UICollectionViewCell *cell = [self.collectionView cellForItemAtIndexPath:ip];
    [self showBookActionSheetForBook:self.filteredBooks[(NSUInteger)ip.item]
                          sourceRect:(cell ? cell.bounds : CGRectMake(pt.x, pt.y, 1.0, 1.0))
                          sourceView:(cell ?: self.collectionView)];
}

- (void)handleListLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [gr locationInView:self.tableView];
    NSIndexPath *ip = [self.tableView indexPathForRowAtPoint:pt];
    if (!ip || (NSUInteger)ip.row >= self.filteredBooks.count) return;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:ip];
    [self showBookActionSheetForBook:self.filteredBooks[(NSUInteger)ip.row]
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
    return (NSInteger)self.filteredBooks.count;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
referenceSizeForHeaderInSection:(NSInteger)section {
    (void)collectionViewLayout;
    (void)section;
    if (![self shouldShowContinueReadingHero]) {
        return CGSizeZero;
    }
    return CGSizeMake(CGRectGetWidth(collectionView.bounds), 152.0);
}

- (UICollectionReusableView *)collectionView:(UICollectionView *)collectionView
           viewForSupplementaryElementOfKind:(NSString *)kind
                                 atIndexPath:(NSIndexPath *)indexPath {
    K93ContinueReadingHeaderView *header =
        [collectionView dequeueReusableSupplementaryViewOfKind:kind
                                           withReuseIdentifier:@"ContinueReadingHeader"
                                                  forIndexPath:indexPath];
    if (self.continueReadingBook) {
        K93Book *hero = self.continueReadingBook;
        [header.heroView configureWithBook:hero theme:self.currentTheme];
        __weak typeof(self) weakSelf = self;
        __weak K93ContinueReadingHeaderView *weakHeader = header;
        header.heroView.onResumeTapped = ^{
            [weakSelf openBook:weakSelf.continueReadingBook];
        };
        [self loadCoverForBook:hero
                    targetSize:CGSizeMake(160.0, 240.0)
                      intoView:header.heroView.coverImageView
                 pathValidator:^BOOL(NSString *path) {
                     return [weakHeader.heroView.representedPath isEqualToString:path];
                 }];
    }
    return header;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    K93BookGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"BookGridCell"
                                                                      forIndexPath:indexPath];
    K93Book *book = self.filteredBooks[(NSUInteger)indexPath.item];
    cell.representedPath = book.filePath;
    [cell applyTheme:self.currentTheme];

    cell.titleLabel.text = book.title.length > 0 ? book.title : book.fileName;
    cell.authorLabel.text = book.author.length > 0 ? book.author : k93_formatFileSize(book.fileSize);
    cell.formatPill.text = K93BookFormatBadgeTitle(book.format);
    cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:book.format];
    cell.progressValue = book.progress;
    cell.percentLabel.text = [NSString stringWithFormat:@"%.0f%%", book.progress * 100.0];
    [cell setNeedsLayout];

    __weak K93BookGridCell *weakCell = cell;
    [self loadCoverForBook:book
                targetSize:CGSizeMake(168.0, 252.0)
                  intoView:cell.coverView
             pathValidator:^BOOL(NSString *path) {
                 return [weakCell.representedPath isEqualToString:path];
             }];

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
    /* Exact 2:3 cover height + 64pt metadata & progress area */
    CGFloat cellH = floor(cellW * 1.5) + 64.0;
    return CGSizeMake(cellW, cellH);
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)collectionView;
    if ((NSUInteger)indexPath.item < self.filteredBooks.count) {
        [self openBook:self.filteredBooks[(NSUInteger)indexPath.item]];
    }
}

#pragma mark - UITableViewDataSource & Delegate (List)

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.filteredBooks.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93BookListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"BookListCell"
                                                            forIndexPath:indexPath];
    K93Book *book = self.filteredBooks[(NSUInteger)indexPath.row];
    cell.representedPath = book.filePath;
    [cell applyTheme:self.currentTheme];

    cell.titleLabel.text = book.title.length > 0 ? book.title : book.fileName;
    NSString *metaDetail = (K93BookFormatIsAudiobook(book.format) && book.durationSeconds > 1.0)
        ? K93FormatDurationSeconds(book.durationSeconds)
        : k93_formatFileSize(book.fileSize);
    cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ - %@",
                               (book.author.length > 0 ? book.author : @"Unknown Author"),
                               metaDetail];
    cell.formatPill.text = K93BookFormatBadgeTitle(book.format);
    cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:book.format];
    cell.progressValue = book.progress;
    cell.progressLabel.text = [NSString stringWithFormat:@"%.0f%%", book.progress * 100.0];
    [cell setNeedsLayout];

    __weak K93BookListCell *weakCell = cell;
    [self loadCoverForBook:book
                targetSize:CGSizeMake(48.0, 72.0)
                  intoView:cell.thumbView
             pathValidator:^BOOL(NSString *path) {
                 return [weakCell.representedPath isEqualToString:path];
             }];

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row < self.filteredBooks.count) {
        [self openBook:self.filteredBooks[(NSUInteger)indexPath.row]];
    }
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    return YES;
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (editingStyle == UITableViewCellEditingStyleDelete && (NSUInteger)indexPath.row < self.filteredBooks.count) {
        K93Book *book = self.filteredBooks[(NSUInteger)indexPath.row];
        [self confirmDeleteForBook:book fromPresenter:self dismissDetailsOnDelete:NO];
    }
}

@end
