#import "K93LibraryViewController.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93BookCoverGenerator.h"
#import "K93BookDetailsViewController.h"
#import "K93ModuleRegistry.h"
#import "K93MemoryCoordinator.h"
#import "K93PDFReaderViewController.h"
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
#import "K93DjVuReaderViewController.h"
#endif
#import "K93TextReaderViewController.h"
#import "K93CBZReaderViewController.h"
#import "K93AudioPlayerViewController.h"
#import "K93KoSyncClient.h"
#import "K93HTTPClient.h"
#import "K93ModalDismissHelper.h"
#import "K93OverlayViewController.h"
#import "K93GlassAssetFactory.h"

#import <math.h>

NSString * const K93LibraryGridDensityDefaultsKey = @"k93_library_grid_density";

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

static NSString *k93_shortMediaLabel(K93MediaScope scope) {
    switch (scope) {
        case K93MediaScopeAll:       return @"All";
        case K93MediaScopeBooks:     return @"Books";
        case K93MediaScopeDocuments: return @"PDF";
        case K93MediaScopeComics:    return @"Comics";
        case K93MediaScopeAudio:     return @"Audio";
    }
    return @"All";
}

static NSString *k93_fullMediaLabel(K93MediaScope scope) {
    switch (scope) {
        case K93MediaScopeAll:       return @"All Items";
        case K93MediaScopeBooks:     return @"Books";
        case K93MediaScopeDocuments: return @"PDF & DjVu";
        case K93MediaScopeComics:    return @"Comics";
        case K93MediaScopeAudio:     return @"Audiobooks";
    }
    return @"All Items";
}

static NSString *k93_browseModeLabel(K93LibraryBrowseMode mode) {
    switch (mode) {
        case K93LibraryBrowseModeGrid:        return @"Grid";
        case K93LibraryBrowseModeSeries:      return @"Series";
        case K93LibraryBrowseModeAuthors:     return @"Authors";
        case K93LibraryBrowseModeCollections: return @"Collections";
        case K93LibraryBrowseModeFolders:     return @"Folders";
    }
    return @"Grid";
}

static BOOL k93_bookMatchesStatus(K93Book *book, K93LibraryStatusFilter filter) {
    if (!book) return NO;
    switch (filter) {
        case K93LibraryStatusFilterAll:      return YES;
        case K93LibraryStatusFilterUnread:   return (book.readingStatus == K93ReadingStatusUnread);
        case K93LibraryStatusFilterReading:  return (book.readingStatus == K93ReadingStatusReading);
        case K93LibraryStatusFilterFinished: return (book.readingStatus == K93ReadingStatusFinished);
    }
    return YES;
}

static NSString *k93_statusFilterLabel(K93LibraryStatusFilter filter) {
    switch (filter) {
        case K93LibraryStatusFilterAll:      return @"All";
        case K93LibraryStatusFilterUnread:   return @"Unread";
        case K93LibraryStatusFilterReading:  return @"Reading";
        case K93LibraryStatusFilterFinished: return @"Finished";
    }
    return @"All";
}

static NSString *k93_readingStatusLabel(K93ReadingStatus st) {
    switch (st) {
        case K93ReadingStatusReading:  return @"Reading";
        case K93ReadingStatusFinished: return @"Finished";
        case K93ReadingStatusUnread:
        default:                       return @"Unread";
    }
}

static NSString *k93_libFormatFileSize(int64_t bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
}

static NSString *k93_libProgressSummary(K93Book *book) {
    if (!book) return @"";
    NSInteger pct = (NSInteger)llround(MAX(0.0, MIN(1.0, book.progress)) * 100.0);
    if (K93BookFormatIsAudiobook(book.format)) {
        if (book.durationSeconds > 1.0 && (book.lastPositionSeconds > 0.5 || book.progress > 0.0 || book.lastOpened > 0.0)) {
            return [NSString stringWithFormat:@"%ld%% | %@ / %@",
                    (long)pct,
                    K93FormatDurationSeconds(book.lastPositionSeconds),
                    K93FormatDurationSeconds(book.durationSeconds)];
        }
        if (book.durationSeconds > 1.0) {
            return [NSString stringWithFormat:@"New | %@", K93FormatDurationSeconds(book.durationSeconds)];
        }
        if (book.progress > 0.0) {
            return [NSString stringWithFormat:@"%ld%% listened", (long)pct];
        }
        return [NSString stringWithFormat:@"New | %@", k93_libFormatFileSize(book.fileSize)];
    }

    if (book.totalPages > 0 && (book.lastOpened > 0.0 || book.progress > 0.0 || book.currentPage > 0)) {
        NSInteger dispPage = MIN(book.totalPages, MAX(1, book.currentPage + 1));
        if (book.currentChapter > 0 &&
            book.format != K93BookFormatPDF &&
            book.format != K93BookFormatDjVu &&
            book.format != K93BookFormatCBZ) {
            return [NSString stringWithFormat:@"%ld%% | Ch %ld | p. %ld of %ld",
                    (long)pct, (long)(book.currentChapter + 1), (long)dispPage, (long)book.totalPages];
        }
        return [NSString stringWithFormat:@"%ld%% | p. %ld of %ld",
                (long)pct, (long)dispPage, (long)book.totalPages];
    }
    if (book.progress > 0.0) {
        if (book.currentChapter > 0) {
            return [NSString stringWithFormat:@"%ld%% | Ch %ld",
                    (long)pct, (long)(book.currentChapter + 1)];
        }
        return [NSString stringWithFormat:@"%ld%% read", (long)pct];
    }
    if (book.lastOpened > 0.0) {
        return @"Opened | p. 1";
    }
    return [NSString stringWithFormat:@"New | %@", k93_libFormatFileSize(book.fileSize)];
}

static NSArray<K93Book *> *k93_libSortSeriesVolumes(NSArray<K93Book *> *books) {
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

static UIImage *k93_libSelectionBadgeImage(BOOL selected, UIColor *accent, UIColor *canvas, UIColor *hairline) {
    CGSize sz = CGSizeMake(24.0f, 24.0f);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 1.0f);
    CGRect circleRect = CGRectMake(2.0f, 2.0f, 20.0f, 20.0f);
    UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:circleRect];
    if (selected) {
        [accent setFill];
        [circle fill];
        [[UIColor whiteColor] setStroke];
        circle.lineWidth = 1.5f;
        [circle stroke];

        UIBezierPath *check = [UIBezierPath bezierPath];
        check.lineWidth = 2.0f;
        check.lineCapStyle = kCGLineCapRound;
        check.lineJoinStyle = kCGLineJoinRound;
        [check moveToPoint:CGPointMake(7.0f, 12.0f)];
        [check addLineToPoint:CGPointMake(10.5f, 15.5f)];
        [check addLineToPoint:CGPointMake(17.0f, 8.5f)];
        [[UIColor whiteColor] setStroke];
        [check stroke];
    } else {
        [[canvas colorWithAlphaComponent:0.90f] setFill];
        [circle fill];
        [hairline setStroke];
        circle.lineWidth = 1.5f;
        [circle stroke];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

#pragma mark - Specular Glass Dismissible Active-Filter Pill Header (CoreGraphics Circular Close Icon)

@interface K93ActiveFilterPillView : UIView
@property (nonatomic, strong) UIControl *pillControl;
@property (nonatomic, strong) UIImageView *pillBgView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIImageView *closeIconView;
@property (nonatomic, copy, nullable) void (^onClearTapped)(void);
- (void)configureWithText:(NSString *)text theme:(K93Theme *)theme;
@end

@implementation K93ActiveFilterPillView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;

        _pillControl = [[UIControl alloc] initWithFrame:CGRectZero];
        _pillControl.backgroundColor = [UIColor clearColor];
        [_pillControl addTarget:self action:@selector(handleClear) forControlEvents:UIControlEventTouchUpInside];
        [_pillControl addTarget:self action:@selector(handlePressDown) forControlEvents:UIControlEventTouchDown];
        [_pillControl addTarget:self action:@selector(handlePressUp)
               forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self addSubview:_pillControl];

        _pillBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _pillBgView.userInteractionEnabled = NO;
        [_pillControl addSubview:_pillBgView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.5f] ?: [UIFont systemFontOfSize:13.5f];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.backgroundColor = [UIColor clearColor];
        _titleLabel.userInteractionEnabled = NO;
        [_pillControl addSubview:_titleLabel];

        _closeIconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _closeIconView.contentMode = UIViewContentModeCenter;
        _closeIconView.userInteractionEnabled = NO;
        [_pillControl addSubview:_closeIconView];
    }
    return self;
}

- (void)handlePressDown {
    self.pillControl.alpha = 0.72f;
}

- (void)handlePressUp {
    self.pillControl.alpha = 1.0f;
}

- (void)handleClear {
    if (self.onClearTapped) self.onClearTapped();
}

- (void)configureWithText:(NSString *)text theme:(K93Theme *)theme {
    self.backgroundColor = theme.libraryBackgroundColor;
    NSString *cleanText = text ?: @"";
    self.titleLabel.text = cleanText;
    self.titleLabel.textColor = theme.primaryOnGlassColor;
    self.pillBgView.image = [K93GlassAssetFactory capsulePillImageForTheme:theme];
    self.closeIconView.image = [K93GlassAssetFactory circularCloseIconWithColor:theme.primaryOnGlassColor
                                                                backgroundColor:theme.activePillFillColor
                                                                           size:18.0f];
    self.pillControl.accessibilityLabel = [NSString stringWithFormat:@"Clear filter %@", cleanText];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.bounds));
    if (w < 40.0f || h < 20.0f) return;

    const CGFloat sidePad = 24.0f;
    const CGFloat leftInset = 14.0f;
    const CGFloat gap = 8.0f;
    const CGFloat iconSize = 18.0f;
    const CGFloat rightInset = 10.0f;
    const CGFloat maxPillW = MAX(100.0f, w - sidePad * 2.0f);
    const CGFloat maxTextW = MAX(40.0f, maxPillW - leftInset - gap - iconSize - rightInset);

    CGSize tsz = [self.titleLabel sizeThatFits:CGSizeMake(maxTextW, 20.0f)];
    CGFloat textW = ceilf((float)MIN(maxTextW, tsz.width));
    CGFloat pillW = floorf((float)MIN(maxPillW, MAX(92.0f, leftInset + textW + gap + iconSize + rightInset)));
    CGFloat pillH = 36.0f; /* >= 36 px touch target */
    CGFloat pillY = floorf((float)((h - pillH) * 0.5f));

    self.pillControl.frame = CGRectMake(sidePad, pillY, pillW, pillH);
    self.pillBgView.frame = self.pillControl.bounds;
    self.titleLabel.frame = CGRectMake(leftInset, floorf((float)((pillH - 18.0f) * 0.5f)), textW, 18.0f);
    self.closeIconView.frame = CGRectMake(pillW - rightInset - iconSize,
                                          floorf((float)((pillH - iconSize) * 0.5f)),
                                          iconSize, iconSize);
}

@end

@interface K93ActiveFilterHeaderReusableView : UICollectionReusableView
@property (nonatomic, strong) K93ActiveFilterPillView *pillView;
@end

@implementation K93ActiveFilterHeaderReusableView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        _pillView = [[K93ActiveFilterPillView alloc] initWithFrame:self.bounds];
        _pillView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_pillView];
    }
    return self;
}

@end

#pragma mark - 2:3 Grid Cover Cell (ZERO FBO Masks, Opaque Pre-Clipped BGRX Covers)

@interface K93BookGridCell : UICollectionViewCell
@property (nonatomic, strong) UIView *stackEdgeTop;
@property (nonatomic, strong) UIView *stackEdgeMid;
@property (nonatomic, strong) UIView *coverFrameView;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UIImageView *selectionBadgeView;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, assign) BOOL isSeriesStack;
@property (nonatomic, assign) BOOL selectionMode;
@property (nonatomic, assign) BOOL itemSelected;
@property (nonatomic, copy) NSString *representedPath;
@property (nonatomic, assign) K93ThemeMode representedThemeMode;
- (void)applyTheme:(K93Theme *)theme;
- (void)updateSelectionAppearanceWithTheme:(K93Theme *)theme
                             selectedBadge:(UIImage *)selectedImg
                           unselectedBadge:(UIImage *)unselectedImg;
@end

@implementation K93BookGridCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        self.contentView.opaque = YES;
        self.layer.cornerRadius = 0.0f;
        self.contentView.layer.cornerRadius = 0.0f;

        _stackEdgeTop = [[UIView alloc] initWithFrame:CGRectZero];
        _stackEdgeTop.opaque = YES;
        _stackEdgeTop.layer.borderWidth = 1.0f;
        _stackEdgeTop.hidden = YES;
        [self.contentView addSubview:_stackEdgeTop];

        _stackEdgeMid = [[UIView alloc] initWithFrame:CGRectZero];
        _stackEdgeMid.opaque = YES;
        _stackEdgeMid.layer.borderWidth = 1.0f;
        _stackEdgeMid.hidden = YES;
        [self.contentView addSubview:_stackEdgeMid];

        _coverFrameView = [[UIView alloc] initWithFrame:CGRectZero];
        _coverFrameView.opaque = YES;
        [self.contentView addSubview:_coverFrameView];

        /* Pre-clipped 4 px opaque BGRX image: cornerRadius = 0, ZERO offscreen FBO mask! */
        _coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES; /* cornerRadius == 0 => pure hardware scissor rect */
        _coverView.layer.cornerRadius = 0.0f;
        _coverView.opaque = YES;
        [_coverFrameView addSubview:_coverView];

        _selectionBadgeView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _selectionBadgeView.contentMode = UIViewContentModeCenter;
        _selectionBadgeView.hidden = YES;
        [self.contentView addSubview:_selectionBadgeView];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:11.0f] ?: [UIFont boldSystemFontOfSize:11.0f];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.opaque = YES;
        [self.contentView addSubview:_formatPill];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0f] ?: [UIFont systemFontOfSize:13.0f];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        [self.contentView addSubview:_titleLabel];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.opaque = YES;
        [self.contentView addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.opaque = YES;
        [_progressTrack addSubview:_progressFill];
    }
    return self;
}

- (void)applyTheme:(K93Theme *)theme {
    UIColor *bg = theme.libraryBackgroundColor;
    self.backgroundColor = bg;
    self.contentView.backgroundColor = bg;
    self.stackEdgeTop.backgroundColor = theme.libraryChipBackgroundColor;
    self.stackEdgeTop.layer.borderColor = theme.hairlineColor.CGColor;
    self.stackEdgeMid.backgroundColor = theme.libraryCardColor;
    self.stackEdgeMid.layer.borderColor = theme.hairlineColor.CGColor;
    self.coverFrameView.backgroundColor = bg;
    self.coverView.backgroundColor = bg;
    self.titleLabel.backgroundColor = bg;
    self.titleLabel.textColor = theme.inkColor;
    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;
}

- (void)updateSelectionAppearanceWithTheme:(K93Theme *)theme
                             selectedBadge:(UIImage *)selectedImg
                           unselectedBadge:(UIImage *)unselectedImg {
    self.selectionBadgeView.hidden = !self.selectionMode;
    if (self.selectionMode) {
        self.selectionBadgeView.image = self.itemSelected ? selectedImg : unselectedImg;
        self.coverFrameView.layer.borderWidth = self.itemSelected ? 2.0f : 0.0f;
        self.coverFrameView.layer.borderColor = self.itemSelected ? theme.accentColor.CGColor : nil;
    } else {
        self.coverFrameView.layer.borderWidth = 0.0f;
        self.coverFrameView.layer.borderColor = nil;
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    /* Preserve coverView.image + representedPath so reloadData on unchanged rows never blinks! */
    self.progressValue = 0.0;
    self.isSeriesStack = NO;
    self.selectionMode = NO;
    self.itemSelected = NO;
    self.selectionBadgeView.hidden = YES;
    self.coverFrameView.transform = CGAffineTransformIdentity;
    self.coverFrameView.layer.borderWidth = 0.0f;
    self.stackEdgeTop.hidden = YES;
    self.stackEdgeMid.hidden = YES;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.contentView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.contentView.bounds));
    CGFloat coverH = floorf((float)(w * 1.5f)); /* 162 -> 243 Portrait, 176 -> 264 Landscape */
    if (coverH > h - 42.0f) {
        coverH = floorf((float)MAX(60.0f, h - 42.0f));
    }

    if (self.isSeriesStack) {
        self.stackEdgeTop.hidden = NO;
        self.stackEdgeMid.hidden = NO;
        self.stackEdgeTop.frame = CGRectMake(12.0f, 0.0f, MAX(20.0f, w - 24.0f), 5.0f);
        self.stackEdgeMid.frame = CGRectMake(6.0f, 4.0f, MAX(20.0f, w - 12.0f), 5.0f);
        self.coverFrameView.frame = CGRectMake(0.0f, 8.0f, w, coverH - 8.0f);
    } else {
        self.stackEdgeTop.hidden = YES;
        self.stackEdgeMid.hidden = YES;
        self.coverFrameView.frame = CGRectMake(0.0f, 0.0f, w, coverH);
    }
    self.coverView.frame = self.coverFrameView.bounds;

    CGFloat pillW = self.isSeriesStack ? 54.0f : 44.0f;
    CGFloat pillY = self.isSeriesStack ? 14.0f : 6.0f;
    self.formatPill.frame = CGRectMake(w - pillW - 6.0f, pillY, pillW, 18.0f);
    self.selectionBadgeView.frame = CGRectMake(6.0f, pillY - 2.0f, 24.0f, 24.0f);

    /* Exact 42 px footer: 4 px top pad + 32 px 2-line title + 3 px gap + 3 px progress bar */
    self.titleLabel.frame = CGRectMake(0.0f, coverH + 4.0f, w, 32.0f);

    CGFloat barY = h - 3.0f;
    self.progressTrack.frame = CGRectMake(0.0f, barY, w, 3.0f);
    CGFloat clamped = (CGFloat)MAX(0.0, MIN(1.0, self.progressValue));
    CGFloat fillW = (clamped > 0.0) ? MAX(3.0f, floorf((float)(w * clamped))) : 0.0f;
    self.progressFill.frame = CGRectMake(0.0f, 0.0f, MIN(w, fillW), 3.0f);
}

@end

#pragma mark - Clean Flat List Row Cell (ZERO FBO Masks)

@interface K93BookListCell : UITableViewCell
@property (nonatomic, strong) UIView *stackEdgeBack;
@property (nonatomic, strong) UIView *thumbFrameView;
@property (nonatomic, strong) UIImageView *thumbView;
@property (nonatomic, strong) UIImageView *selectionBadgeView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, assign) double progressValue;
@property (nonatomic, assign) BOOL isSeriesStack;
@property (nonatomic, assign) BOOL selectionMode;
@property (nonatomic, assign) BOOL itemSelected;
@property (nonatomic, copy) NSString *representedPath;
@property (nonatomic, assign) K93ThemeMode representedThemeMode;
- (void)applyTheme:(K93Theme *)theme;
- (void)updateSelectionAppearanceWithTheme:(K93Theme *)theme
                             selectedBadge:(UIImage *)selectedImg
                           unselectedBadge:(UIImage *)unselectedImg;
@end

@implementation K93BookListCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.opaque = YES;
        self.contentView.opaque = YES;
        self.selectedBackgroundView = [[UIView alloc] initWithFrame:CGRectZero];

        _stackEdgeBack = [[UIView alloc] initWithFrame:CGRectZero];
        _stackEdgeBack.opaque = YES;
        _stackEdgeBack.layer.borderWidth = 1.0f;
        _stackEdgeBack.hidden = YES;
        [self.contentView addSubview:_stackEdgeBack];

        _thumbFrameView = [[UIView alloc] initWithFrame:CGRectZero];
        _thumbFrameView.opaque = YES;
        [self.contentView addSubview:_thumbFrameView];

        _thumbView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _thumbView.contentMode = UIViewContentModeScaleAspectFill;
        _thumbView.clipsToBounds = YES; /* cornerRadius == 0 => hardware scissor rect */
        _thumbView.layer.cornerRadius = 0.0f;
        _thumbView.opaque = YES;
        [_thumbFrameView addSubview:_thumbView];

        _selectionBadgeView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _selectionBadgeView.contentMode = UIViewContentModeCenter;
        _selectionBadgeView.hidden = YES;
        [self.contentView addSubview:_selectionBadgeView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont boldSystemFontOfSize:15.0f];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        [self.contentView addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:12.0f] ?: [UIFont systemFontOfSize:12.0f];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.opaque = YES;
        [self.contentView addSubview:_subtitleLabel];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:11.0f] ?: [UIFont boldSystemFontOfSize:11.0f];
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
        _progressLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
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
    self.stackEdgeBack.layer.borderColor = theme.hairlineColor.CGColor;
    self.thumbFrameView.backgroundColor = bg;
    self.thumbView.backgroundColor = bg;
    self.titleLabel.backgroundColor = bg;
    self.titleLabel.textColor = theme.inkColor;
    self.subtitleLabel.backgroundColor = bg;
    self.subtitleLabel.textColor = theme.mutedColor;
    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;
    self.progressLabel.backgroundColor = bg;
    self.progressLabel.textColor = theme.mutedColor;
    self.selectedBackgroundView.backgroundColor = theme.libraryChipBackgroundColor;
}

- (void)updateSelectionAppearanceWithTheme:(K93Theme *)theme
                             selectedBadge:(UIImage *)selectedImg
                           unselectedBadge:(UIImage *)unselectedImg {
    self.selectionBadgeView.hidden = !self.selectionMode;
    if (self.selectionMode) {
        self.selectionBadgeView.image = self.itemSelected ? selectedImg : unselectedImg;
        self.thumbFrameView.layer.borderWidth = self.itemSelected ? 2.0f : 0.0f;
        self.thumbFrameView.layer.borderColor = self.itemSelected ? theme.accentColor.CGColor : nil;
    } else {
        self.thumbFrameView.layer.borderWidth = 0.0f;
        self.thumbFrameView.layer.borderColor = nil;
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.progressValue = 0.0;
    self.isSeriesStack = NO;
    self.selectionMode = NO;
    self.itemSelected = NO;
    self.selectionBadgeView.hidden = YES;
    self.thumbFrameView.transform = CGAffineTransformIdentity;
    self.thumbFrameView.layer.borderWidth = 0.0f;
    self.stackEdgeBack.hidden = YES;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.contentView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.contentView.bounds));

    CGFloat thumbH = h - 18.0f;
    CGFloat thumbW = floorf((float)(thumbH * (2.0f / 3.0f)));
    CGFloat leftX = self.selectionMode ? 52.0f : 24.0f;
    self.selectionBadgeView.frame = CGRectMake(18.0f, floorf((float)((h - 24.0f) * 0.5f)), 24.0f, 24.0f);
    if (self.isSeriesStack) {
        self.stackEdgeBack.hidden = NO;
        self.stackEdgeBack.frame = CGRectMake(leftX + 4.0f, 6.0f, thumbW - 8.0f, 4.0f);
        self.thumbFrameView.frame = CGRectMake(leftX, 10.0f, thumbW, thumbH - 2.0f);
    } else {
        self.stackEdgeBack.hidden = YES;
        self.thumbFrameView.frame = CGRectMake(leftX, 9.0f, thumbW, thumbH);
    }
    self.thumbView.frame = self.thumbFrameView.bounds;

    CGFloat textX = CGRectGetMaxX(self.thumbFrameView.frame) + 14.0f;
    CGFloat rightEdge = w - 24.0f;
    CGFloat pillW = self.isSeriesStack ? 56.0f : 48.0f;

    self.formatPill.frame = CGRectMake(rightEdge - pillW, 14.0f, pillW, 18.0f);
    self.progressLabel.frame = CGRectMake(rightEdge - 56.0f, h - 25.0f, 56.0f, 15.0f);

    CGFloat titleW = MAX(80.0f, rightEdge - textX - pillW - 10.0f);
    self.titleLabel.frame = CGRectMake(textX, 12.0f, titleW, 21.0f);
    self.subtitleLabel.frame = CGRectMake(textX, 35.0f, titleW, 18.0f);

    CGFloat barW = MAX(80.0f, rightEdge - textX - 66.0f);
    self.progressTrack.frame = CGRectMake(textX, h - 18.0f, barW, 3.0f);
    CGFloat clamped = (CGFloat)MAX(0.0, MIN(1.0, self.progressValue));
    CGFloat fillW = (clamped > 0.0) ? MAX(3.0f, floorf((float)(barW * clamped))) : 0.0f;
    self.progressFill.frame = CGRectMake(0.0f, 0.0f, MIN(barW, fillW), 3.0f);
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
@property (nonatomic, copy, nullable) void (^coverLoader)(K93Book *book, CGSize size, UIColor *bg, UIImageView *iv, BOOL preserve, BOOL (^validator)(NSString *path));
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
    self.tableView.rowHeight = 84.0f;
    self.tableView.backgroundColor = self.theme.libraryBackgroundColor;
    self.tableView.separatorColor = self.theme.hairlineColor;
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
        bar.titleTextAttributes = @{ NSForegroundColorAttributeName: self.theme.inkColor };
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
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
    NSString *newPath = book.filePath ?: @"";
    BOOL same = ([cell.representedPath isEqualToString:newPath] && cell.representedThemeMode == self.theme.mode);
    cell.representedPath = newPath;
    cell.representedThemeMode = self.theme.mode;
    cell.isSeriesStack = NO;
    [cell applyTheme:self.theme];

    NSString *baseTitle = book.title.length > 0 ? book.title : book.fileName;
    if (self.entryKind == K93ShelfEntryKindSeries && book.seriesIndex > 0.0) {
        if (fabs(book.seriesIndex - round(book.seriesIndex)) < 0.001) {
            cell.titleLabel.text = [NSString stringWithFormat:@"#%ld | %@", (long)llround(book.seriesIndex), baseTitle];
        } else {
            cell.titleLabel.text = [NSString stringWithFormat:@"#%.1f | %@", book.seriesIndex, baseTitle];
        }
    } else {
        cell.titleLabel.text = baseTitle;
    }

    cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ | %@",
                               k93_readingStatusLabel(book.readingStatus),
                               k93_libProgressSummary(book)];
    cell.formatPill.text = K93BookFormatBadgeTitle(book.format);
    cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:book.format];
    cell.progressValue = book.progress;
    cell.progressLabel.text = [NSString stringWithFormat:@"%.0f%%", book.progress * 100.0];
    [cell setNeedsLayout];

    if (self.coverLoader) {
        __weak K93BookListCell *weakCell = cell;
        self.coverLoader(book, CGSizeMake(44.0f, 66.0f), self.theme.libraryCardColor, cell.thumbView, same, ^BOOL(NSString *path) {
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
                                        UITableViewDelegate, K93BookDetailsViewControllerDelegate>

@property (nonatomic, strong) NSArray<K93Book *> *allBooks;
@property (nonatomic, strong) NSArray<K93Book *> *filteredBooks;
@property (nonatomic, strong) NSArray<K93ShelfEntry *> *shelfEntries;

@property (nonatomic, assign, readwrite) BOOL isGridMode;
@property (nonatomic, assign, readwrite) K93LibraryGridDensity gridDensity;
@property (nonatomic, assign, readwrite) K93SortOrder sortOrder;
@property (nonatomic, assign, readwrite) K93MediaScope activeMediaScope;
@property (nonatomic, assign, readwrite) K93LibraryBrowseMode browseMode;
@property (nonatomic, assign, readwrite) K93LibraryStatusFilter activeStatusFilter;
@property (nonatomic, assign, readwrite) BOOL groupSeriesEnabled;
@property (nonatomic, assign) int64_t activeCollectionId;
@property (nonatomic, copy) NSString *activeCollectionName;
@property (nonatomic, copy, readwrite) NSString *searchQuery;

@property (nonatomic, assign) CGFloat lastLayoutWidth;
@property (nonatomic, strong) K93Theme *currentTheme;

@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) K93ActiveFilterPillView *tableFilterHeader;
@property (nonatomic, strong) UILabel *emptyLabel;

@property (nonatomic, assign, readwrite) BOOL isSelectionMode;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *selectedBookIds;
@property (nonatomic, strong) UIImage *selectedBadgeImage;
@property (nonatomic, strong) UIImage *unselectedBadgeImage;

@property (nonatomic, weak, nullable) UIView *pressedAnimTarget;
@property (nonatomic, weak, nullable) UIView *pressedBorderTarget;

@property (nonatomic, strong) dispatch_queue_t searchQueue;
@property (nonatomic, assign) NSUInteger searchGeneration;
@property (nonatomic, copy, nullable) dispatch_block_t pendingSearchBlock;

@property (nonatomic, strong) dispatch_queue_t coverGenQueue;
@property (nonatomic, weak, nullable) K93BookDetailsViewController *presentedDetailsVC;

@end

@implementation K93LibraryViewController

+ (K93LibraryGridDensity)savedGridDensity {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    id raw = [ud objectForKey:K93LibraryGridDensityDefaultsKey];
    if (raw == nil) {
        return K93LibraryGridDensityStandard;
    }
    NSInteger v = [ud integerForKey:K93LibraryGridDensityDefaultsKey];
    if (v == K93LibraryGridDensityCompact ||
        v == K93LibraryGridDensityStandard ||
        v == K93LibraryGridDensityLarge) {
        return (K93LibraryGridDensity)v;
    }
    return K93LibraryGridDensityStandard;
}

+ (NSString *)displayNameForGridDensity:(K93LibraryGridDensity)density {
    switch (density) {
        case K93LibraryGridDensityCompact:  return @"Compact";
        case K93LibraryGridDensityLarge:    return @"Large";
        case K93LibraryGridDensityStandard:
        default:                            return @"Standard";
    }
}

+ (NSInteger)columnCountForGridDensity:(K93LibraryGridDensity)density containerWidth:(CGFloat)width {
    BOOL isLandscape = (width >= 900.0f);
    if (width < 460.0f) {
        return (density == K93LibraryGridDensityCompact) ? 3 : 2;
    }
    switch (density) {
        case K93LibraryGridDensityCompact:
            return isLandscape ? 6 : 5;
        case K93LibraryGridDensityLarge:
            return isLandscape ? 4 : 3;
        case K93LibraryGridDensityStandard:
        default:
            return isLandscape ? 5 : 4;
    }
}

- (void)gridSpacingForDensity:(K93LibraryGridDensity)density
                    outMargin:(CGFloat *)outMargin
                       outGap:(CGFloat *)outGap {
    if (density == K93LibraryGridDensityCompact) {
        if (outMargin) *outMargin = 20.0f;
        if (outGap) *outGap = 16.0f;
    } else {
        if (outMargin) *outMargin = 24.0f;
        if (outGap) *outGap = 24.0f;
    }
}

- (void)applyFlowLayoutMetricsForDensity:(K93LibraryGridDensity)density {
    UICollectionViewFlowLayout *flow = (UICollectionViewFlowLayout *)self.collectionView.collectionViewLayout;
    if (![flow isKindOfClass:[UICollectionViewFlowLayout class]]) return;
    CGFloat margin = 24.0f;
    CGFloat gap = 24.0f;
    [self gridSpacingForDensity:density outMargin:&margin outGap:&gap];
    flow.minimumInteritemSpacing = gap;
    flow.minimumLineSpacing = gap;
    flow.sectionInset = UIEdgeInsetsMake(0.0f, margin, 24.0f, margin);
}

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _allBooks = @[];
        _filteredBooks = @[];
        _shelfEntries = @[];
        _isGridMode = YES;
        _gridDensity = [[self class] savedGridDensity];
        _sortOrder = K93SortOrderRecent;
        _activeMediaScope = K93MediaScopeAll;
        _browseMode = K93LibraryBrowseModeGrid;
        _activeStatusFilter = K93LibraryStatusFilterAll;
        _groupSeriesEnabled = YES;
        _activeCollectionId = 0;
        _activeCollectionName = @"";
        _searchQuery = @"";
        _currentTheme = [K93Theme currentGlobalTheme];
        _selectedBookIds = [NSMutableSet set];
        _searchQueue = dispatch_queue_create("org.olekkut.k93reader.ui.search", DISPATCH_QUEUE_SERIAL);
        _coverGenQueue = dispatch_queue_create("org.olekkut.k93reader.ui.covergen", DISPATCH_QUEUE_CONCURRENT);
        self.title = @"Library";
    }
    return self;
}

- (void)dealloc {
    if (_pendingSearchBlock) {
        dispatch_block_cancel(_pendingSearchBlock);
        _pendingSearchBlock = nil;
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSUInteger)selectedBookCount {
    return self.selectedBookIds.count;
}

- (BOOL)hasActiveFilterPill {
    return (self.activeMediaScope != K93MediaScopeAll ||
            self.browseMode != K93LibraryBrowseModeGrid ||
            self.activeStatusFilter != K93LibraryStatusFilterAll ||
            self.activeCollectionId > 0 ||
            self.searchQuery.length > 0);
}

- (NSString *)activeFilterSummaryText {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (self.activeCollectionId > 0 && self.activeCollectionName.length > 0) {
        [parts addObject:[NSString stringWithFormat:@"Collection: %@", self.activeCollectionName]];
    } else {
        if (self.activeMediaScope != K93MediaScopeAll) {
            [parts addObject:k93_fullMediaLabel(self.activeMediaScope)];
        }
        if (self.browseMode != K93LibraryBrowseModeGrid) {
            [parts addObject:k93_browseModeLabel(self.browseMode)];
        }
    }
    if (self.activeStatusFilter != K93LibraryStatusFilterAll) {
        [parts addObject:k93_statusFilterLabel(self.activeStatusFilter)];
    }
    if (self.searchQuery.length > 0) {
        [parts addObject:[NSString stringWithFormat:@"Search: %@", self.searchQuery]];
    }
    return [parts componentsJoinedByString:@" | "];
}

- (NSString *)leftPillTitle {
    if (self.activeCollectionId > 0 && self.activeCollectionName.length > 0) {
        return self.activeCollectionName;
    }
    if (self.activeMediaScope != K93MediaScopeAll) {
        return [NSString stringWithFormat:@"%@ (%lu)",
                k93_shortMediaLabel(self.activeMediaScope),
                (unsigned long)self.filteredBooks.count];
    }
    if (self.browseMode != K93LibraryBrowseModeGrid) {
        return k93_browseModeLabel(self.browseMode);
    }
    if (self.activeStatusFilter != K93LibraryStatusFilterAll) {
        return k93_statusFilterLabel(self.activeStatusFilter);
    }
    return @"Collections";
}

- (void)notifyShellStateChanged {
    if (self.onShellStateChanged) {
        self.onShellStateChanged();
    }
}

- (void)setBottomContentInset:(CGFloat)bottomContentInset {
    if (fabs(_bottomContentInset - bottomContentInset) < 0.5) return;
    _bottomContentInset = bottomContentInset;
    if (self.isViewLoaded) {
        [self updateScrollInsets];
    }
}

#pragma mark - View Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.automaticallyAdjustsScrollViewInsets = NO;

    /* Edge-to-edge 2:3 cover grid (density-configurable: Compact / Standard / Large) */
    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    self.collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    [self applyFlowLayoutMetricsForDensity:self.gridDensity];
    self.collectionView.opaque = YES;
    self.collectionView.alwaysBounceVertical = YES;
    self.collectionView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    [self.collectionView registerClass:[K93BookGridCell class] forCellWithReuseIdentifier:@"BookGridCell"];
    [self.collectionView registerClass:[K93ActiveFilterHeaderReusableView class]
            forSupplementaryViewOfKind:UICollectionElementKindSectionHeader
                   withReuseIdentifier:@"FilterPillHeader"];
    UILongPressGestureRecognizer *gridLP =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleGridLongPress:)];
    gridLP.minimumPressDuration = 0.35;
    [self.collectionView addGestureRecognizer:gridLP];
    [self.view addSubview:self.collectionView];

    /* Edge-to-edge List View */
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.opaque = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 84.0f;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    self.tableView.hidden = YES;
    [self.tableView registerClass:[K93BookListCell class] forCellReuseIdentifier:@"BookListCell"];
    UILongPressGestureRecognizer *listLP =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleListLongPress:)];
    listLP.minimumPressDuration = 0.35;
    [self.tableView addGestureRecognizer:listLP];
    [self.view addSubview:self.tableView];

    __weak typeof(self) weakSelf = self;
    self.tableFilterHeader = [[K93ActiveFilterPillView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 768.0f, 48.0f)];
    self.tableFilterHeader.onClearTapped = ^{
        [weakSelf resetAllFilters];
    };

    self.emptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:15.0f] ?: [UIFont systemFontOfSize:15.0f];
    self.emptyLabel.opaque = YES;
    self.emptyLabel.hidden = YES;
    [self.view addSubview:self.emptyLabel];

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

    [self applyTheme:[K93Theme currentGlobalTheme]];
    [self updateScrollInsets];
    [self reloadBooksFromDatabase];
    [self reloadLibraryFromDisk];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[K93LibraryManager sharedManager] restoreDefaultMemoryCacheLimit];
    K93Theme *latest = [K93Theme currentGlobalTheme];
    if (latest.mode != self.currentTheme.mode) {
        [self applyTheme:latest];
    }
    [self reloadBooksFromDatabase];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self endLongPressHighlight];
}

- (void)updateScrollInsets {
    UIEdgeInsets inset = UIEdgeInsetsMake(84.0f, 0.0f, 24.0f + self.bottomContentInset, 0.0f);
    if (fabs(self.collectionView.contentInset.top - inset.top) > 0.5 ||
        fabs(self.collectionView.contentInset.bottom - inset.bottom) > 0.5) {
        self.collectionView.contentInset = inset;
        self.collectionView.scrollIndicatorInsets = inset;
    }
    if (fabs(self.tableView.contentInset.top - inset.top) > 0.5 ||
        fabs(self.tableView.contentInset.bottom - inset.bottom) > 0.5) {
        self.tableView.contentInset = inset;
        self.tableView.scrollIndicatorInsets = inset;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.view.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.view.bounds));
    CGRect full = CGRectMake(0.0f, 0.0f, w, h);
    self.collectionView.frame = full;
    self.tableView.frame = full;
    self.emptyLabel.frame = CGRectInset(CGRectMake(0.0f, 84.0f, w, MAX(120.0f, h - 108.0f)), 48.0f, 48.0f);
    [self updateScrollInsets];

    if (fabs(w - self.lastLayoutWidth) > 0.5f) {
        self.lastLayoutWidth = w;
        [self updateTableFilterHeaderForWidth:w];
        [self.collectionView.collectionViewLayout invalidateLayout];
    }
}

#pragma mark - Theme

- (void)applyTheme:(K93Theme *)theme {
    self.currentTheme = theme ?: [K93Theme currentGlobalTheme];
    UIColor *bg = self.currentTheme.libraryBackgroundColor;
    self.view.backgroundColor = bg;
    self.collectionView.backgroundColor = bg;
    self.tableView.backgroundColor = bg;
    self.tableView.separatorColor = self.currentTheme.hairlineColor;
    self.emptyLabel.backgroundColor = bg;
    self.emptyLabel.textColor = self.currentTheme.mutedColor;

    self.selectedBadgeImage = k93_libSelectionBadgeImage(YES,
                                                         self.currentTheme.accentColor,
                                                         self.currentTheme.elevatedColor,
                                                         self.currentTheme.hairlineColor);
    self.unselectedBadgeImage = k93_libSelectionBadgeImage(NO,
                                                           self.currentTheme.accentColor,
                                                           self.currentTheme.elevatedColor,
                                                           self.currentTheme.hairlineColor);

    [self updateTableFilterHeaderForWidth:CGRectGetWidth(self.view.bounds)];
    [self.collectionView reloadData];
    [self.tableView reloadData];
}

- (void)handleThemeChangedNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self applyTheme:[K93Theme currentGlobalTheme]];
    });
}

- (void)handleLibraryChangedNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadBooksFromDatabase];
    });
}

- (void)handleModuleRegistryChangedNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadBooksFromDatabase];
    });
}

#pragma mark - Filter Header & Collections Popover

- (void)resetAllFilters {
    self.activeMediaScope = K93MediaScopeAll;
    self.browseMode = K93LibraryBrowseModeGrid;
    self.activeStatusFilter = K93LibraryStatusFilterAll;
    self.activeCollectionId = 0;
    self.activeCollectionName = @"";
    self.searchQuery = @"";
    [self reloadBooksFromDatabase];
    [self notifyShellStateChanged];
}

- (void)updateTableFilterHeaderForWidth:(CGFloat)width {
    if ([self hasActiveFilterPill]) {
        CGFloat w = MAX(320.0f, floorf((float)width));
        self.tableFilterHeader.frame = CGRectMake(0.0f, 0.0f, w, 48.0f);
        [self.tableFilterHeader configureWithText:[self activeFilterSummaryText] theme:self.currentTheme];
        if (self.tableView.tableHeaderView != self.tableFilterHeader) {
            self.tableView.tableHeaderView = self.tableFilterHeader;
        }
    } else if (self.tableView.tableHeaderView != nil) {
        self.tableView.tableHeaderView = nil;
    }
}

- (void)presentCollectionsPopoverFromHostView:(nullable UIView *)hostView {
    K93CollectionsPopoverController *pop = [[K93CollectionsPopoverController alloc] initWithTheme:self.currentTheme];
    pop.backdropSourceView = hostView ?: self.view.window ?: self.view;
    pop.selectedMediaScope = self.activeMediaScope;
    pop.selectedBrowseMode = self.browseMode;
    pop.selectedStatusFilter = self.activeStatusFilter;
    pop.groupSeriesEnabled = self.groupSeriesEnabled;
    pop.selectedCollectionId = self.activeCollectionId;
    pop.collections = [[K93Database sharedDatabase] allCollections] ?: @[];

    __weak typeof(self) weakSelf = self;
    pop.onSelectMediaScope = ^(K93MediaScope scope) {
        weakSelf.activeCollectionId = 0;
        weakSelf.activeCollectionName = @"";
        weakSelf.activeMediaScope = scope;
        [weakSelf reloadBooksFromDatabase];
        [weakSelf notifyShellStateChanged];
    };
    pop.onSelectBrowseMode = ^(K93LibraryBrowseMode mode) {
        weakSelf.activeCollectionId = 0;
        weakSelf.activeCollectionName = @"";
        weakSelf.browseMode = mode;
        [weakSelf reloadBooksFromDatabase];
        [weakSelf notifyShellStateChanged];
    };
    pop.onToggleGroupSeries = ^(BOOL enabled) {
        weakSelf.groupSeriesEnabled = enabled;
        [weakSelf reloadBooksFromDatabase];
    };
    pop.onSelectStatusFilter = ^(K93LibraryStatusFilter filter) {
        weakSelf.activeStatusFilter = filter;
        [weakSelf reloadBooksFromDatabase];
        [weakSelf notifyShellStateChanged];
    };
    pop.onSelectCollection = ^(K93Collection *col) {
        weakSelf.activeCollectionId = col.collectionId;
        weakSelf.activeCollectionName = col.name ?: @"Collection";
        weakSelf.browseMode = K93LibraryBrowseModeGrid;
        [weakSelf reloadBooksFromDatabase];
        [weakSelf notifyShellStateChanged];
    };
    pop.onRequestNewCollection = ^{
        [weakSelf promptNewCollection];
    };
    pop.onResetAllFilters = ^{
        [weakSelf resetAllFilters];
    };

    UIViewController *presenter = self.parentViewController ?: self;
    [pop presentFromViewController:presenter];
}

- (void)promptNewCollection {
    __weak typeof(self) weakSelf = self;
    [K93ThemedPromptController presentPromptFrom:(self.parentViewController ?: self)
                                           title:@"New Collection"
                                         message:@"Create a custom collection to group books."
                                     placeholder:@"Collection name"
                                     initialText:@""
                                    keyboardType:UIKeyboardTypeDefault
                                    confirmTitle:@"Create"
                                           theme:self.currentTheme
                                        onSubmit:^(NSString *value) {
        NSString *name = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length == 0) return;
        [[K93Database sharedDatabase] createCollectionWithName:name];
        [weakSelf reloadBooksFromDatabase];
    }];
}

#pragma mark - Shell Actions (Search, Layout, Sort, Multi-Select)

- (void)setSearchQueryText:(NSString *)query {
    NSString *next = query ?: @"";
    if ([next isEqualToString:self.searchQuery]) return;
    self.searchQuery = next;
    [self scheduleDebouncedSearch];
}

- (void)toggleGridListMode {
    self.isGridMode = !self.isGridMode;
    self.collectionView.hidden = !self.isGridMode;
    self.tableView.hidden = self.isGridMode;
    if (self.isGridMode) {
        [self.collectionView reloadData];
    } else {
        [self updateTableFilterHeaderForWidth:CGRectGetWidth(self.view.bounds)];
        [self.tableView reloadData];
    }
    [self notifyShellStateChanged];
}

- (void)setGridDensityAndReload:(K93LibraryGridDensity)density {
    K93LibraryGridDensity norm = (density == K93LibraryGridDensityCompact ||
                                  density == K93LibraryGridDensityLarge)
        ? density
        : K93LibraryGridDensityStandard;
    self.gridDensity = norm;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:(NSInteger)norm forKey:K93LibraryGridDensityDefaultsKey];
    [ud synchronize];

    if (self.isViewLoaded) {
        [self applyFlowLayoutMetricsForDensity:norm];
        [self.collectionView.collectionViewLayout invalidateLayout];
        [self.collectionView reloadData];
    }
    [self notifyShellStateChanged];
}

- (void)setSortOrderAndReload:(K93SortOrder)order {
    if (self.sortOrder == order) return;
    self.sortOrder = order;
    [self reloadBooksFromDatabase];
    [self notifyShellStateChanged];
}

- (void)enterSelectionMode {
    [self endLongPressHighlight];
    [self.selectedBookIds removeAllObjects];
    self.isSelectionMode = YES;
    [self.collectionView reloadData];
    [self.tableView reloadData];
    [self notifyShellStateChanged];
}

- (void)exitSelectionMode {
    self.isSelectionMode = NO;
    [self.selectedBookIds removeAllObjects];
    [self.collectionView reloadData];
    [self.tableView reloadData];
    [self notifyShellStateChanged];
}

- (NSArray<NSNumber *> *)visibleBookIds {
    NSMutableOrderedSet<NSNumber *> *ids = [NSMutableOrderedSet orderedSet];
    for (K93ShelfEntry *entry in self.shelfEntries) {
        for (K93Book *b in entry.books) {
            if (b.bookId > 0) {
                [ids addObject:@(b.bookId)];
            }
        }
    }
    return ids.array;
}

- (BOOL)isEntrySelected:(K93ShelfEntry *)entry {
    if (!entry || entry.books.count == 0) return NO;
    BOOL anyValid = NO;
    for (K93Book *b in entry.books) {
        if (b.bookId > 0) {
            anyValid = YES;
            if (![self.selectedBookIds containsObject:@(b.bookId)]) {
                return NO;
            }
        }
    }
    return anyValid;
}

- (void)toggleSelectionForEntry:(K93ShelfEntry *)entry {
    if (!entry || entry.books.count == 0) return;
    BOOL currentlySelected = [self isEntrySelected:entry];
    for (K93Book *b in entry.books) {
        if (b.bookId > 0) {
            if (currentlySelected) {
                [self.selectedBookIds removeObject:@(b.bookId)];
            } else {
                [self.selectedBookIds addObject:@(b.bookId)];
            }
        }
    }
    [self.collectionView reloadData];
    [self.tableView reloadData];
    [self notifyShellStateChanged];
}

- (void)toggleSelectAllBooks {
    NSArray<NSNumber *> *visible = [self visibleBookIds];
    if (visible.count == 0) return;
    BOOL allSelected = YES;
    for (NSNumber *bid in visible) {
        if (![self.selectedBookIds containsObject:bid]) {
            allSelected = NO;
            break;
        }
    }
    if (allSelected) {
        [self.selectedBookIds removeAllObjects];
    } else {
        [self.selectedBookIds addObjectsFromArray:visible];
    }
    [self.collectionView reloadData];
    [self.tableView reloadData];
    [self notifyShellStateChanged];
}

- (NSArray<K93Book *> *)selectedBooksFromAll {
    NSMutableArray<K93Book *> *out = [NSMutableArray array];
    for (K93Book *b in self.allBooks) {
        if (b.bookId > 0 && [self.selectedBookIds containsObject:@(b.bookId)]) {
            [out addObject:b];
        }
    }
    return out;
}

- (void)triggerBatchCollectionFromView:(nullable UIView *)sourceView rect:(CGRect)rect {
    NSArray<NSNumber *> *ids = self.selectedBookIds.allObjects;
    if (ids.count == 0) return;

    K93Database *db = [K93Database sharedDatabase];
    NSArray<K93Collection *> *cols = [db allCollections] ?: @[];
    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (K93Collection *c in cols) {
        [actions addObject:[K93MenuAction actionWithTitle:c.name
                                                 iconName:@"chapters"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            [db batchUpdateBookIds:ids
                        seriesName:nil
                     readingStatus:nil
                    collectionName:c.name
           resetProgressWhenUnread:NO
                    alsoResetStats:NO];
            [weakSelf reloadBooksFromDatabase];
            [weakSelf exitSelectionMode];
        }]];
    }
    [actions addObject:[K93MenuAction actionWithTitle:@"Create New Collection"
                                             iconName:@"plus"
                                                style:K93MenuActionStyleDefault
                                              handler:^{
        [K93ThemedPromptController presentPromptFrom:(weakSelf.parentViewController ?: weakSelf)
                                               title:@"New Collection"
                                             message:@"Create a collection and add selected books."
                                         placeholder:@"Collection name"
                                         initialText:@""
                                        keyboardType:UIKeyboardTypeDefault
                                        confirmTitle:@"Add"
                                               theme:weakSelf.currentTheme
                                            onSubmit:^(NSString *value) {
            NSString *name = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (name.length == 0) return;
            [db batchUpdateBookIds:ids
                        seriesName:nil
                     readingStatus:nil
                    collectionName:name
           resetProgressWhenUnread:NO
                    alsoResetStats:NO];
            [weakSelf reloadBooksFromDatabase];
            [weakSelf exitSelectionMode];
        }];
    }]];
    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];

    [K93ThemedMenuController presentMenuFrom:(self.parentViewController ?: self)
                                       title:[NSString stringWithFormat:@"Add %lu Books to Collection", (unsigned long)ids.count]
                                     message:nil
                                     actions:actions
                                  sourceView:sourceView
                                  sourceRect:rect
                                       theme:self.currentTheme];
}

- (void)triggerBatchStatusFromView:(nullable UIView *)sourceView rect:(CGRect)rect {
    NSArray<NSNumber *> *ids = self.selectedBookIds.allObjects;
    if (ids.count == 0) return;

    K93Database *db = [K93Database sharedDatabase];
    __weak typeof(self) weakSelf = self;
    K93MenuAction *readAct = [K93MenuAction actionWithTitle:@"Mark as Read (Finished)"
                                                   iconName:@"check"
                                                      style:K93MenuActionStyleDefault
                                                    handler:^{
        [db batchUpdateBookIds:ids
                    seriesName:nil
                 readingStatus:@(K93ReadingStatusFinished)
                collectionName:nil
       resetProgressWhenUnread:NO
                alsoResetStats:NO];
        [weakSelf reloadBooksFromDatabase];
        [weakSelf exitSelectionMode];
    }];
    K93MenuAction *unreadAct = [K93MenuAction actionWithTitle:@"Mark as Unread (Reset Progress)"
                                                     iconName:@"book"
                                                        style:K93MenuActionStyleDefault
                                                      handler:^{
        [db batchUpdateBookIds:ids
                    seriesName:nil
                 readingStatus:@(K93ReadingStatusUnread)
                collectionName:nil
       resetProgressWhenUnread:YES
                alsoResetStats:NO];
        [weakSelf reloadBooksFromDatabase];
        [weakSelf exitSelectionMode];
    }];
    K93MenuAction *cancelAct = [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil];

    [K93ThemedMenuController presentMenuFrom:(self.parentViewController ?: self)
                                       title:[NSString stringWithFormat:@"Update %lu Selected", (unsigned long)ids.count]
                                     message:nil
                                     actions:@[readAct, unreadAct, cancelAct]
                                  sourceView:sourceView
                                  sourceRect:rect
                                       theme:self.currentTheme];
}

- (void)triggerBatchDeleteFromView:(nullable UIView *)sourceView rect:(CGRect)rect {
    (void)sourceView;
    (void)rect;
    NSArray<K93Book *> *picked = [self selectedBooksFromAll];
    if (picked.count == 0) return;

    int64_t totalBytes = 0;
    for (K93Book *b in picked) {
        if (b.fileSize > 0) totalBytes += b.fileSize;
    }

    NSString *title = [NSString stringWithFormat:@"Delete %lu %@?",
                       (unsigned long)picked.count,
                       (picked.count == 1) ? @"Book" : @"Books"];
    NSString *msg = [NSString stringWithFormat:@"Permanently delete %lu selected %@ (%@) from this iPad? This cannot be undone.",
                     (unsigned long)picked.count,
                     (picked.count == 1) ? @"item" : @"items",
                     k93_libFormatFileSize(totalBytes)];
    __weak typeof(self) weakSelf = self;
    [K93ThemedAlertController presentConfirmFrom:(self.parentViewController ?: self)
                                           title:title
                                         message:msg
                                    confirmTitle:@"Delete"
                                     destructive:YES
                                     cancelTitle:@"Cancel"
                                           theme:self.currentTheme
                                       onConfirm:^{
        K93AudiobookSession *session = [K93AudiobookSession sharedSession];
        K93LibraryManager *mgr = [K93LibraryManager sharedManager];
        for (K93Book *b in picked) {
            if (session.hasActiveBook && [session.book.filePath isEqualToString:b.filePath]) {
                [session closeSession];
            }
            NSError *err = nil;
            [mgr deleteBook:b error:&err];
        }
        [weakSelf reloadBooksFromDatabase];
        [weakSelf exitSelectionMode];
    }];
}

#pragma mark - Data Loading, FTS4 Search & Shelf Entries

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
    NSArray<K93Book *> *sorted = k93_libSortSeriesVolumes(rawBooks);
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
    entry.badgeText = [NSString stringWithFormat:@"%lu VOL", (unsigned long)sorted.count];
    NSString *author = lead.author.length > 0 ? lead.author : @"Series";
    entry.subtitle = [NSString stringWithFormat:@"%@ | %lu volumes", author, (unsigned long)sorted.count];
    return entry;
}

- (NSArray<K93ShelfEntry *> *)buildShelfEntriesFromBooks:(NSArray<K93Book *> *)books
                                              browseMode:(K93LibraryBrowseMode)browseMode
                                             groupSeries:(BOOL)groupSeriesEnabled
                                             searchQuery:(NSString *)searchQuery {
    NSMutableArray<K93ShelfEntry *> *entries = [NSMutableArray array];

    if (browseMode == K93LibraryBrowseModeGrid) {
        BOOL collapseSeries = (groupSeriesEnabled && searchQuery.length == 0 && self.activeCollectionId == 0);
        if (!collapseSeries) {
            for (K93Book *b in books) {
                K93ShelfEntry *e = [[K93ShelfEntry alloc] init];
                e.kind = K93ShelfEntryKindBook;
                e.leadBook = b;
                e.books = @[b];
                e.title = b.title.length > 0 ? b.title : b.fileName;
                e.subtitle = b.author.length > 0 ? b.author : k93_libFormatFileSize(b.fileSize);
                e.badgeText = K93BookFormatBadgeTitle(b.format);
                e.progress = b.progress;
                [entries addObject:e];
            }
            return entries;
        }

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
            e.subtitle = b.author.length > 0 ? b.author : k93_libFormatFileSize(b.fileSize);
            e.badgeText = K93BookFormatBadgeTitle(b.format);
            e.progress = b.progress;
            [entries addObject:e];
        }
        return entries;
    }

    if (browseMode == K93LibraryBrowseModeSeries) {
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

    if (browseMode == K93LibraryBrowseModeAuthors) {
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
            e.subtitle = [NSString stringWithFormat:@"%lu %@",
                          (unsigned long)group.count, (group.count == 1 ? @"book" : @"books")];
            [entries addObject:e];
        }
        return entries;
    }

    if (browseMode == K93LibraryBrowseModeCollections) {
        K93Database *db = [K93Database sharedDatabase];
        NSMutableSet<NSNumber *> *allowedIds = [NSMutableSet setWithCapacity:books.count];
        for (K93Book *b in books) [allowedIds addObject:@(b.bookId)];

        NSArray<K93Collection *> *collections = [db allCollections] ?: @[];
        for (K93Collection *col in collections) {
            NSArray<K93Book *> *colBooks = [db booksInCollectionId:col.collectionId] ?: @[];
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
            e.subtitle = [NSString stringWithFormat:@"Collection | %lu %@",
                          (unsigned long)visible.count, (visible.count == 1 ? @"book" : @"books")];
            [entries addObject:e];
        }
        return entries;
    }

    /* Folders browse mode */
    NSMutableDictionary<NSString *, NSMutableArray<K93Book *> *> *byFolder = [NSMutableDictionary dictionary];
    for (K93Book *b in books) {
        NSString *rel = b.folderRelPath.length > 0 ? b.folderRelPath : @"/ (Root)";
        NSMutableArray *arr = byFolder[rel];
        if (!arr) {
            arr = [NSMutableArray array];
            byFolder[rel] = arr;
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
        e.title = rel;
        e.leadBook = fBooks.firstObject;
        e.books = fBooks;
        e.progress = (fBooks.count > 0) ? (sumProg / (double)fBooks.count) : 0.0;
        e.badgeText = @"DIR";
        e.subtitle = [NSString stringWithFormat:@"Folder | %lu %@",
                      (unsigned long)fBooks.count, (fBooks.count == 1 ? @"item" : @"items")];
        [entries addObject:e];
    }
    return entries;
}

- (void)applyFilteredBooks:(NSArray<K93Book *> *)matched
              shelfEntries:(NSArray<K93ShelfEntry *> *)entries {
    self.filteredBooks = matched ?: @[];
    self.shelfEntries = entries ?: @[];

    if (self.shelfEntries.count == 0) {
        if (self.allBooks.count == 0) {
            self.emptyLabel.text = @"Your library is empty.\nOpen Discover or Web Server in the top bar to add Books, PDFs, Comics, or Audiobooks.";
        } else if (self.searchQuery.length > 0) {
            self.emptyLabel.text = [NSString stringWithFormat:@"No titles, authors, series, highlights, or notes match \"%@\".", self.searchQuery];
        } else if (self.browseMode == K93LibraryBrowseModeSeries) {
            self.emptyLabel.text = @"No series detected yet.\nAdd EPUB/FB2/CBZ books with series metadata or upload folders via Web Server.";
        } else if (self.browseMode == K93LibraryBrowseModeCollections) {
            self.emptyLabel.text = @"No collections yet.\nTap Collections in the top-left bar to create one.";
        } else {
            self.emptyLabel.text = [NSString stringWithFormat:@"No %@ items match the current filter.",
                                    k93_fullMediaLabel(self.activeMediaScope)];
        }
        self.emptyLabel.hidden = NO;
    } else {
        self.emptyLabel.hidden = YES;
    }

    [self updateTableFilterHeaderForWidth:CGRectGetWidth(self.view.bounds)];
    [self.collectionView.collectionViewLayout invalidateLayout];
    [self.collectionView reloadData];
    [self.tableView reloadData];
    [self notifyShellStateChanged];
}

- (NSArray<K93Book *> *)filterBooks:(NSArray<K93Book *> *)queried
                         mediaScope:(K93MediaScope)mediaScope
                       statusFilter:(K93LibraryStatusFilter)statusFilter
                       collectionId:(int64_t)collectionId {
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    NSSet<NSNumber *> *collectionIds = nil;
    if (collectionId > 0) {
        NSArray<K93Book *> *colBooks = [[K93Database sharedDatabase] booksInCollectionId:collectionId] ?: @[];
        NSMutableSet<NSNumber *> *set = [NSMutableSet setWithCapacity:colBooks.count];
        for (K93Book *cb in colBooks) [set addObject:@(cb.bookId)];
        collectionIds = set;
    }

    NSMutableArray<K93Book *> *matched = [NSMutableArray arrayWithCapacity:queried.count];
    for (K93Book *b in queried) {
        if (![reg isBookFormatEnabled:b.format]) continue;
        if (collectionIds && ![collectionIds containsObject:@(b.bookId)]) continue;
        if (mediaScope != K93MediaScopeAll &&
            K93MediaScopeForBookFormat(b.format) != mediaScope) {
            continue;
        }
        if (!k93_bookMatchesStatus(b, statusFilter)) {
            continue;
        }
        [matched addObject:b];
    }
    return matched;
}

- (void)scheduleDebouncedSearch {
    if (self.pendingSearchBlock) {
        dispatch_block_cancel(self.pendingSearchBlock);
        self.pendingSearchBlock = nil;
    }

    NSUInteger gen = ++self.searchGeneration;
    NSString *queryCopy = [self.searchQuery copy] ?: @"";
    K93SortOrder sortOrder = self.sortOrder;
    K93MediaScope mediaScope = self.activeMediaScope;
    K93LibraryStatusFilter statusFilter = self.activeStatusFilter;
    K93LibraryBrowseMode browseMode = self.browseMode;
    BOOL groupSeries = self.groupSeriesEnabled;
    int64_t colId = self.activeCollectionId;

    __weak typeof(self) weakSelf = self;
    dispatch_block_t debounceBlock = dispatch_block_create(0, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.searchGeneration != gen) return;
        dispatch_async(strongSelf.searchQueue, ^{
            __strong typeof(weakSelf) bgSelf = weakSelf;
            if (!bgSelf || bgSelf.searchGeneration != gen) return;

            NSArray<K93Book *> *queried = [[K93LibraryManager sharedManager] booksSortedBy:sortOrder searchQuery:queryCopy] ?: @[];
            if (bgSelf.searchGeneration != gen) return;

            NSArray<K93Book *> *matched = [bgSelf filterBooks:queried
                                                   mediaScope:mediaScope
                                                 statusFilter:statusFilter
                                                 collectionId:colId];
            if (bgSelf.searchGeneration != gen) return;

            NSArray<K93ShelfEntry *> *entries = [bgSelf buildShelfEntriesFromBooks:matched
                                                                        browseMode:browseMode
                                                                       groupSeries:groupSeries
                                                                       searchQuery:queryCopy];
            if (bgSelf.searchGeneration != gen) return;

            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) mainSelf = weakSelf;
                if (!mainSelf || mainSelf.searchGeneration != gen) return;
                [mainSelf applyFilteredBooks:matched shelfEntries:entries];
            });
        });
    });

    self.pendingSearchBlock = debounceBlock;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(180 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(),
                   debounceBlock);
}

- (void)reloadBooksFromDatabase {
    if (self.pendingSearchBlock) {
        dispatch_block_cancel(self.pendingSearchBlock);
        self.pendingSearchBlock = nil;
    }
    self.searchGeneration++;

    K93LibraryManager *mgr = [K93LibraryManager sharedManager];
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];

    NSArray<K93Book *> *rawRecent = [mgr booksSortedBy:K93SortOrderRecent searchQuery:@""] ?: @[];
    NSMutableArray<K93Book *> *recentAll = [NSMutableArray arrayWithCapacity:rawRecent.count];
    for (K93Book *b in rawRecent) {
        if ([reg isBookFormatEnabled:b.format]) {
            [recentAll addObject:b];
        }
    }
    self.allBooks = recentAll;

    NSArray<K93Book *> *queried = [mgr booksSortedBy:self.sortOrder searchQuery:self.searchQuery] ?: @[];
    NSArray<K93Book *> *matched = [self filterBooks:queried
                                         mediaScope:self.activeMediaScope
                                       statusFilter:self.activeStatusFilter
                                       collectionId:self.activeCollectionId];
    NSArray<K93ShelfEntry *> *entries = [self buildShelfEntriesFromBooks:matched
                                                              browseMode:self.browseMode
                                                             groupSeries:self.groupSeriesEnabled
                                                             searchQuery:self.searchQuery];
    [self applyFilteredBooks:matched shelfEntries:entries];
}

#pragma mark - Zero-Blink Async Cover Loading + Opaque BGRX Pre-Clipping

- (void)loadCoverForBook:(K93Book *)book
              targetSize:(CGSize)targetSize
         backgroundColor:(UIColor *)bgColor
                intoView:(UIImageView *)imageView
        preserveExisting:(BOOL)preserveExisting
           pathValidator:(BOOL (^)(NSString *path))validator {
    if (!book || !imageView) return;
    NSString *targetPath = [book.filePath copy] ?: @"";
    K93LibraryManager *mgr = [K93LibraryManager sharedManager];
    UIColor *effectiveBg = bgColor ?: self.currentTheme.libraryBackgroundColor;

    UIImage *cachedEmbedded = [mgr cachedCoverImageForBook:book
                                           backgroundColor:effectiveBg
                                              cornerRadius:4.0f];
    if (cachedEmbedded) {
        imageView.image = cachedEmbedded;
        return;
    }

    UIImage *cachedGen = [[K93BookCoverGenerator sharedGenerator] cachedCoverImageForBook:book size:targetSize];
    if (cachedGen) {
        UIImage *clippedGen = [K93LibraryManager preclipImage:cachedGen
                                                       toSize:targetSize
                                              backgroundColor:effectiveBg
                                                 cornerRadius:4.0f];
        imageView.image = clippedGen;
        if ([mgr isKnownCoverMissForBook:book]) {
            return;
        }
    } else if (!preserveExisting) {
        /* NEVER blank existing cell image during reloadData when representedPath matches! */
        imageView.image = nil;
    }

    __weak typeof(self) weakSelf = self;
    __weak UIImageView *weakImageView = imageView;
    [mgr coverImageForBook:book
                targetSize:targetSize
           backgroundColor:effectiveBg
              cornerRadius:4.0f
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
            UIImage *clipped = generated
                ? [K93LibraryManager preclipImage:generated
                                           toSize:targetSize
                                  backgroundColor:effectiveBg
                                     cornerRadius:4.0f]
                : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                UIImageView *iv = weakImageView;
                if (iv && validator && validator(targetPath)) {
                    iv.image = clipped;
                }
            });
        });
    }];
}

#pragma mark - Book Opening & Modals

- (UIViewController *)activePresenterViewController {
    return self.parentViewController ?: self.shellHostViewController ?: self;
}

- (nullable UINavigationController *)activeNavigationController {
    return self.navigationController ?: self.parentViewController.navigationController ?: self.shellHostViewController.navigationController;
}

- (void)presentAudiobookSheetForBook:(K93Book *)book {
    if (!book) return;
    /* Lightweight modal over visible Library: do NOT flush cover cache (zero blank-blink!). */
    [[K93MemoryCoordinator sharedCoordinator] notifyDidPresentLightweightModal];
    UINavigationController *nav = [K93AudioPlayerViewController modalSheetNavigationControllerForBook:book];
    UIViewController *presenter = [self activePresenterViewController];
    [presenter presentViewController:nav animated:YES completion:nil];
}

- (void)openBook:(nullable K93Book *)book {
    if (!book) return;

    if (K93BookFormatIsAudiobook(book.format)) {
        [self presentAudiobookSheetForBook:book];
        return;
    }

    /* Tier 1 cover trim (1 MB) strictly for heavy document readers (PDF/DjVu/EPUB/CBZ). */
    [[K93MemoryCoordinator sharedCoordinator] notifyDidEnterReader];

    UIViewController *readerVC = nil;
    if (book.format == K93BookFormatPDF) {
        readerVC = [[K93PDFReaderViewController alloc] initWithBook:book];
    } else if (book.format == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
        readerVC = [[K93DjVuReaderViewController alloc] initWithBook:book];
#else
        [K93ThemedAlertController presentNoticeFrom:[self activePresenterViewController]
                                              title:@"DjVu Unavailable"
                                            message:@"This build was compiled without libdjvulibre."
                                            okTitle:@"OK"
                                              theme:self.currentTheme
                                         completion:nil];
        return;
#endif
    } else if (book.format == K93BookFormatCBZ) {
        readerVC = [[K93CBZReaderViewController alloc] initWithBook:book];
    } else {
        readerVC = [[K93TextReaderViewController alloc] initWithBook:book];
    }
    UINavigationController *nav = [self activeNavigationController];
    [nav pushViewController:readerVC animated:YES];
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
    vc.coverLoader = ^(K93Book *book, CGSize size, UIColor *bg, UIImageView *iv, BOOL preserve, BOOL (^validator)(NSString *path)) {
        [weakSelf loadCoverForBook:book targetSize:size backgroundColor:bg intoView:iv preserveExisting:preserve pathValidator:validator];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [[self activePresenterViewController] presentViewController:nav animated:YES completion:nil];
}

- (void)handleSelectionForEntry:(K93ShelfEntry *)entry {
    if (!entry) return;
    if (self.isSelectionMode) {
        [self toggleSelectionForEntry:entry];
        return;
    }
    if (entry.kind == K93ShelfEntryKindBook) {
        [self openBook:entry.leadBook];
    } else {
        [self presentDetailSheetForEntry:entry];
    }
}

#pragma mark - Context Menus, Book Details, Rename, Reset, Delete & KoSync

- (void)showEntryActionSheet:(K93ShelfEntry *)entry sourceRect:(CGRect)sourceRect sourceView:(UIView *)sourceView {
    if (!entry) return;
    if (entry.kind == K93ShelfEntryKindBook) {
        [self showBookActionSheetForBook:entry.leadBook sourceRect:sourceRect sourceView:sourceView];
        return;
    }
    UIViewController *presenter = [self activePresenterViewController];
    __weak typeof(self) weakSelf = self;

    if (entry.kind == K93ShelfEntryKindCollection && entry.collectionId > 0) {
        K93MenuAction *openAct = [K93MenuAction actionWithTitle:@"Open Collection"
                                                       iconName:@"chapters"
                                                          style:K93MenuActionStyleDefault
                                                        handler:^{
            [weakSelf presentDetailSheetForEntry:entry];
        }];
        K93MenuAction *delAct = [K93MenuAction actionWithTitle:@"Delete Collection"
                                                      iconName:@"trash"
                                                         style:K93MenuActionStyleDestructive
                                                       handler:^{
            [[K93Database sharedDatabase] deleteCollectionWithId:entry.collectionId];
            [weakSelf reloadBooksFromDatabase];
        }];
        K93MenuAction *cancelAct = [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil];
        [K93ThemedMenuController presentMenuFrom:presenter
                                           title:entry.title
                                         message:entry.subtitle
                                         actions:@[openAct, delAct, cancelAct]
                                      sourceView:sourceView
                                      sourceRect:sourceRect
                                           theme:self.currentTheme];
        return;
    }

    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    [actions addObject:[K93MenuAction actionWithTitle:@"View Volumes"
                                             iconName:@"chapters"
                                                style:K93MenuActionStyleDefault
                                              handler:^{
        [weakSelf presentDetailSheetForEntry:entry];
    }]];
    if (entry.leadBook != nil) {
        [actions addObject:[K93MenuAction actionWithTitle:@"Open Latest Volume"
                                                 iconName:@"book"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            [weakSelf openBook:entry.leadBook];
        }]];
    }
    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];
    [K93ThemedMenuController presentMenuFrom:presenter
                                       title:entry.title
                                     message:entry.subtitle
                                     actions:actions
                                  sourceView:sourceView
                                  sourceRect:sourceRect
                                       theme:self.currentTheme];
}

- (void)showBookActionSheetForBook:(K93Book *)book
                        sourceRect:(CGRect)sourceRect
                        sourceView:(nullable UIView *)sourceView {
    if (!book) return;
    BOOL isAudio = K93BookFormatIsAudiobook(book.format);
    NSString *fmt = K93BookFormatBadgeTitle(book.format);
    NSString *seriesLine = book.seriesName.length > 0
        ? [NSString stringWithFormat:@"Series: %@\n", book.seriesName]
        : @"";
    NSString *msg = [NSString stringWithFormat:@"%@%@ | %@ | %@\n%@ | %@",
                     seriesLine,
                     (book.author.length > 0 ? book.author : @"Unknown Author"),
                     fmt,
                     k93_libFormatFileSize(book.fileSize),
                     k93_readingStatusLabel(book.readingStatus),
                     k93_libProgressSummary(book)];

    UIViewController *presenter = [self activePresenterViewController];
    __weak typeof(self) weakSelf = self;

    K93ReadingStatus nextStatus = (book.readingStatus == K93ReadingStatusFinished)
        ? K93ReadingStatusUnread : K93ReadingStatusFinished;
    NSString *statusAction = (nextStatus == K93ReadingStatusFinished) ? @"Mark as Finished" : @"Mark as Unread";

    NSArray<K93MenuAction *> *actions = @[
        [K93MenuAction actionWithTitle:(isAudio ? @"Listen to Audiobook" : @"Open Book")
                              iconName:@"book"
                                 style:K93MenuActionStyleDefault
                               handler:^{ [weakSelf openBook:book]; }],
        [K93MenuAction actionWithTitle:@"Book Details"
                              iconName:@"info"
                                 style:K93MenuActionStyleDefault
                               handler:^{ [weakSelf presentBookDetailsForBook:book]; }],
        [K93MenuAction actionWithTitle:@"Add to Collection"
                              iconName:@"plus"
                                 style:K93MenuActionStyleDefault
                               handler:^{ [weakSelf presentAddToCollectionForBook:book sourceRect:sourceRect sourceView:sourceView]; }],
        [K93MenuAction actionWithTitle:statusAction
                              iconName:@"check"
                                 style:K93MenuActionStyleDefault
                               handler:^{
            [[K93LibraryManager sharedManager] updateReadingStatus:nextStatus forBook:book];
            [weakSelf reloadBooksFromDatabase];
        }],
        [K93MenuAction actionWithTitle:@"Rename Display Title"
                              iconName:@"notes"
                                 style:K93MenuActionStyleDefault
                               handler:^{ [weakSelf promptRenameForBook:book fromPresenter:[weakSelf activePresenterViewController]]; }],
        [K93MenuAction actionWithTitle:(isAudio ? @"Reset Listening Progress" : @"Reset Reading Progress")
                              iconName:@"sync"
                                 style:K93MenuActionStyleDefault
                               handler:^{ [weakSelf confirmResetProgressForBook:book fromPresenter:[weakSelf activePresenterViewController]]; }],
        [K93MenuAction actionWithTitle:(isAudio ? @"Delete Audiobook" : @"Delete Book")
                              iconName:@"trash"
                                 style:K93MenuActionStyleDestructive
                               handler:^{ [weakSelf confirmDeleteForBook:book fromPresenter:[weakSelf activePresenterViewController] dismissDetailsOnDelete:NO]; }],
        [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]
    ];

    [K93ThemedMenuController presentMenuFrom:presenter
                                       title:(book.title.length > 0 ? book.title : book.fileName)
                                     message:msg
                                     actions:actions
                                  sourceView:sourceView
                                  sourceRect:sourceRect
                                       theme:self.currentTheme];
}

- (void)presentAddToCollectionForBook:(K93Book *)book
                           sourceRect:(CGRect)sourceRect
                           sourceView:(nullable UIView *)sourceView {
    if (!book || book.bookId <= 0) return;
    K93Database *db = [K93Database sharedDatabase];
    NSArray<K93Collection *> *cols = [db allCollections] ?: @[];
    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;

    for (K93Collection *c in cols) {
        [actions addObject:[K93MenuAction actionWithTitle:c.name
                                                 iconName:@"chapters"
                                                    style:K93MenuActionStyleDefault
                                                  handler:^{
            [db addBookId:book.bookId toCollectionId:c.collectionId];
            [weakSelf reloadBooksFromDatabase];
        }]];
    }
    [actions addObject:[K93MenuAction actionWithTitle:@"Create New Collection"
                                             iconName:@"plus"
                                                style:K93MenuActionStyleDefault
                                              handler:^{
        [K93ThemedPromptController presentPromptFrom:[weakSelf activePresenterViewController]
                                               title:@"New Collection"
                                             message:@"Create a collection and add this book."
                                         placeholder:@"Collection name"
                                         initialText:@""
                                        keyboardType:UIKeyboardTypeDefault
                                        confirmTitle:@"Add"
                                               theme:weakSelf.currentTheme
                                            onSubmit:^(NSString *value) {
            NSString *name = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (name.length == 0) return;
            K93Collection *created = [db createCollectionWithName:name];
            if (created) {
                [db addBookId:book.bookId toCollectionId:created.collectionId];
                [weakSelf reloadBooksFromDatabase];
            }
        }];
    }]];
    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];

    [K93ThemedMenuController presentMenuFrom:[self activePresenterViewController]
                                       title:@"Add to Collection"
                                     message:book.title
                                     actions:actions
                                  sourceView:sourceView
                                  sourceRect:sourceRect
                                       theme:self.currentTheme];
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
    [[self activePresenterViewController] presentViewController:nav animated:YES completion:nil];
}

- (void)promptRenameForBook:(K93Book *)book fromPresenter:(UIViewController *)presenter {
    if (!book || !presenter) return;
    __weak typeof(self) weakSelf = self;
    [K93ThemedPromptController presentPromptFrom:presenter
                                           title:@"Rename Display Title"
                                         message:@"Update the title displayed in your library (the underlying file is unchanged)."
                                     placeholder:@"Book Title"
                                     initialText:(book.title.length > 0 ? book.title : book.fileName)
                                    keyboardType:UIKeyboardTypeDefault
                                    confirmTitle:@"Save"
                                           theme:self.currentTheme
                                        onSubmit:^(NSString *value) {
        NSString *trimmed = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length == 0) return;
        [[K93LibraryManager sharedManager] renameBook:book toTitle:trimmed];
        [weakSelf reloadBooksFromDatabase];
        if (weakSelf.presentedDetailsVC && weakSelf.presentedDetailsVC.book.bookId == book.bookId) {
            K93Book *refreshed = [[K93Database sharedDatabase] bookForId:book.bookId];
            if (refreshed) {
                [weakSelf.presentedDetailsVC refreshWithBook:refreshed];
            }
        }
    }];
}

- (void)confirmResetProgressForBook:(K93Book *)book fromPresenter:(UIViewController *)presenter {
    if (!book || !presenter) return;
    NSString *title = book.title.length > 0 ? book.title : book.fileName;
    BOOL isAudio = K93BookFormatIsAudiobook(book.format);
    NSString *resetMsg = isAudio
        ? [NSString stringWithFormat:@"Reset \"%@\" back to 0:00 (0%%)?", title]
        : [NSString stringWithFormat:@"Reset \"%@\" back to Page 1 (0%%)? Bookmarks and highlights are kept.", title];
    __weak typeof(self) weakSelf = self;
    [K93ThemedAlertController presentConfirmFrom:presenter
                                           title:(isAudio ? @"Reset Listening Progress?" : @"Reset Reading Progress?")
                                         message:resetMsg
                                    confirmTitle:@"Reset"
                                     destructive:YES
                                     cancelTitle:@"Cancel"
                                           theme:self.currentTheme
                                       onConfirm:^{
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
    }];
}

- (void)confirmDeleteForBook:(K93Book *)book
               fromPresenter:(UIViewController *)presenter
      dismissDetailsOnDelete:(BOOL)dismissDetails {
    if (!book || !presenter) return;
    NSString *title = book.title.length > 0 ? book.title : book.fileName;
    __weak typeof(self) weakSelf = self;
    [K93ThemedAlertController presentConfirmFrom:presenter
                                           title:@"Delete Book?"
                                         message:[NSString stringWithFormat:@"Permanently delete \"%@\" (%@) from this iPad? This cannot be undone.",
                                                  title, k93_libFormatFileSize(book.fileSize)]
                                    confirmTitle:@"Delete"
                                     destructive:YES
                                     cancelTitle:@"Cancel"
                                           theme:self.currentTheme
                                       onConfirm:^{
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
    }];
}

- (void)openKoSyncSettings {
    K93KoSyncClient *sync = [K93KoSyncClient sharedClient];
    NSString *tlsInfo = [K93HTTPClient tlsBackendDescription] ?: @"Mbed TLS";
    NSString *statusLine = sync.lastSyncStatusMessage.length > 0
        ? [NSString stringWithFormat:@"TLS: %@ | %@", tlsInfo, sync.lastSyncStatusMessage]
        : [NSString stringWithFormat:@"TLS: %@ | Server: %@", tlsInfo, (sync.serverURL.length > 0 ? sync.serverURL : @"Not configured")];

    UIViewController *presenter = [self activePresenterViewController];
    __weak typeof(self) weakSelf = self;

    K93MenuAction *serverAct = [K93MenuAction actionWithTitle:@"Server URL & Username"
                                                     subtitle:(sync.username.length > 0 ? sync.username : @"Configure kosync account")
                                                   detailText:nil
                                                     iconName:@"web"
                                                        style:K93MenuActionStyleDefault
                                                      checked:NO
                                                      handler:^{
        K93PromptFieldConfig *urlCfg = [K93PromptFieldConfig fieldWithPlaceholder:@"https://sync.koreader.rocks"
                                                                      initialText:(sync.serverURL ?: @"")
                                                                     keyboardType:UIKeyboardTypeURL];
        urlCfg.label = @"Server URL";
        urlCfg.autocapitalizationType = UITextAutocapitalizationTypeNone;
        urlCfg.autocorrectionType = UITextAutocorrectionTypeNo;

        K93PromptFieldConfig *userCfg = [K93PromptFieldConfig fieldWithPlaceholder:@"Username"
                                                                       initialText:(sync.username ?: @"")
                                                                      keyboardType:UIKeyboardTypeDefault];
        userCfg.label = @"Username";
        userCfg.autocapitalizationType = UITextAutocapitalizationTypeNone;
        userCfg.autocorrectionType = UITextAutocorrectionTypeNo;

        [K93ThemedPromptController presentTwoFieldPromptFrom:[weakSelf activePresenterViewController]
                                                       title:@"KOReader Sync Account"
                                                     message:@"Enter your kosync server URL and username."
                                                  firstField:urlCfg
                                                 secondField:userCfg
                                                confirmTitle:@"Save"
                                                       theme:weakSelf.currentTheme
                                                    onSubmit:^(NSString *urlVal, NSString *userVal) {
            [sync configureServerURL:urlVal username:userVal plainPassword:@""];
        }];
    }];

    K93MenuAction *passAct = [K93MenuAction actionWithTitle:@"Set Password"
                                                   subtitle:(sync.passwordMD5.length > 0 ? @"Password saved (tap to replace)" : @"No password set")
                                                 detailText:nil
                                                   iconName:@"cert"
                                                      style:K93MenuActionStyleDefault
                                                    checked:NO
                                                    handler:^{
        K93PromptFieldConfig *pwCfg = [K93PromptFieldConfig fieldWithPlaceholder:@"Password"
                                                                     initialText:@""
                                                                    keyboardType:UIKeyboardTypeDefault];
        pwCfg.label = @"Password";
        pwCfg.secureTextEntry = YES;
        pwCfg.autocapitalizationType = UITextAutocapitalizationTypeNone;
        pwCfg.autocorrectionType = UITextAutocorrectionTypeNo;
        K93ThemedPromptController *prompt = [[K93ThemedPromptController alloc] initWithTitle:@"KoSync Password"
                                                                                     message:@"Stored locally as MD5 hash for KOReader Sync."
                                                                                      fields:@[pwCfg]
                                                                                confirmTitle:@"Save"
                                                                                 cancelTitle:@"Cancel"
                                                                                       theme:weakSelf.currentTheme];
        prompt.onSubmit = ^(NSArray<NSString *> *values) {
            NSString *pw = values.firstObject ?: @"";
            if (pw.length > 0) {
                [sync configureServerURL:(sync.serverURL ?: @"")
                                username:(sync.username ?: @"")
                           plainPassword:pw];
            }
        };
        [prompt presentFromViewController:[weakSelf activePresenterViewController]];
    }];

    K93MenuAction *testAct = [K93MenuAction actionWithTitle:@"Test Connection"
                                                   iconName:@"sync"
                                                      style:K93MenuActionStyleDefault
                                                    handler:^{
        [sync testConnectionWithCompletion:^(BOOL reachable, NSString *statusMessage) {
            [K93ThemedAlertController presentNoticeFrom:[weakSelf activePresenterViewController]
                                                  title:(reachable ? @"KoSync Connected" : @"KoSync Test Failed")
                                                message:statusMessage ?: @""
                                                okTitle:@"OK"
                                                  theme:weakSelf.currentTheme
                                             completion:nil];
        }];
    }];

    K93MenuAction *cancelAct = [K93MenuAction cancelActionWithTitle:@"Close" handler:nil];

    [K93ThemedMenuController presentMenuFrom:presenter
                                       title:@"KOReader Sync (kosync)"
                                     message:statusLine
                                     actions:@[serverAct, passAct, testAct, cancelAct]
                                  sourceView:nil
                                  sourceRect:CGRectZero
                                       theme:self.currentTheme];
}

#pragma mark - Long Press Highlight

- (void)beginLongPressHighlightOnTarget:(UIView *)animTarget borderView:(UIView *)borderView {
    [self endLongPressHighlight];
    if (!animTarget || !borderView) return;
    self.pressedAnimTarget = animTarget;
    self.pressedBorderTarget = borderView;
    borderView.layer.borderWidth = 2.0f;
    borderView.layer.borderColor = self.currentTheme.accentColor.CGColor;
    [UIView animateWithDuration:0.12
                          delay:0.0
                        options:(UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut)
                     animations:^{
        animTarget.transform = CGAffineTransformMakeScale(0.95f, 0.95f);
    } completion:nil];
}

- (void)endLongPressHighlight {
    UIView *animTarget = self.pressedAnimTarget;
    UIView *borderView = self.pressedBorderTarget;
    self.pressedAnimTarget = nil;
    self.pressedBorderTarget = nil;
    if (borderView) {
        borderView.layer.borderWidth = 0.0f;
        borderView.layer.borderColor = nil;
    }
    if (animTarget) {
        [UIView animateWithDuration:0.15
                              delay:0.0
                            options:(UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut)
                         animations:^{
            animTarget.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

- (void)handleGridLongPress:(UILongPressGestureRecognizer *)gr {
    if (self.isSelectionMode) {
        if (gr.state == UIGestureRecognizerStateEnded ||
            gr.state == UIGestureRecognizerStateCancelled ||
            gr.state == UIGestureRecognizerStateFailed) {
            [self endLongPressHighlight];
        }
        return;
    }
    if (gr.state == UIGestureRecognizerStateBegan) {
        CGPoint pt = [gr locationInView:self.collectionView];
        NSIndexPath *ip = [self.collectionView indexPathForItemAtPoint:pt];
        if (!ip || (NSUInteger)ip.item >= self.shelfEntries.count) return;
        K93BookGridCell *cell = (K93BookGridCell *)[self.collectionView cellForItemAtIndexPath:ip];
        if ([cell isKindOfClass:[K93BookGridCell class]]) {
            [self beginLongPressHighlightOnTarget:cell.coverFrameView borderView:cell.coverFrameView];
        }
        [self showEntryActionSheet:self.shelfEntries[(NSUInteger)ip.item]
                        sourceRect:(cell ? cell.bounds : CGRectMake(pt.x, pt.y, 1.0f, 1.0f))
                        sourceView:(cell ?: self.collectionView)];
    } else if (gr.state == UIGestureRecognizerStateEnded ||
               gr.state == UIGestureRecognizerStateCancelled ||
               gr.state == UIGestureRecognizerStateFailed) {
        [self endLongPressHighlight];
    }
}

- (void)handleListLongPress:(UILongPressGestureRecognizer *)gr {
    if (self.isSelectionMode) {
        if (gr.state == UIGestureRecognizerStateEnded ||
            gr.state == UIGestureRecognizerStateCancelled ||
            gr.state == UIGestureRecognizerStateFailed) {
            [self endLongPressHighlight];
        }
        return;
    }
    if (gr.state == UIGestureRecognizerStateBegan) {
        CGPoint pt = [gr locationInView:self.tableView];
        NSIndexPath *ip = [self.tableView indexPathForRowAtPoint:pt];
        if (!ip || (NSUInteger)ip.row >= self.shelfEntries.count) return;
        K93BookListCell *cell = (K93BookListCell *)[self.tableView cellForRowAtIndexPath:ip];
        if ([cell isKindOfClass:[K93BookListCell class]]) {
            [self beginLongPressHighlightOnTarget:cell.thumbFrameView borderView:cell.thumbFrameView];
        }
        [self showEntryActionSheet:self.shelfEntries[(NSUInteger)ip.row]
                        sourceRect:(cell ? cell.bounds : CGRectMake(pt.x, pt.y, 1.0f, 1.0f))
                        sourceView:(cell ?: self.tableView)];
    } else if (gr.state == UIGestureRecognizerStateEnded ||
               gr.state == UIGestureRecognizerStateCancelled ||
               gr.state == UIGestureRecognizerStateFailed) {
        [self endLongPressHighlight];
    }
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

#pragma mark - UICollectionViewDataSource & Delegate (Exact Integer 2:3 Grid)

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
    if (![self hasActiveFilterPill]) {
        return CGSizeZero;
    }
    return CGSizeMake(floorf((float)CGRectGetWidth(collectionView.bounds)), 48.0f);
}

- (UICollectionReusableView *)collectionView:(UICollectionView *)collectionView
           viewForSupplementaryElementOfKind:(NSString *)kind
                                 atIndexPath:(NSIndexPath *)indexPath {
    K93ActiveFilterHeaderReusableView *header =
        [collectionView dequeueReusableSupplementaryViewOfKind:kind
                                           withReuseIdentifier:@"FilterPillHeader"
                                                  forIndexPath:indexPath];
    header.backgroundColor = self.currentTheme.libraryBackgroundColor;
    [header.pillView configureWithText:[self activeFilterSummaryText] theme:self.currentTheme];
    __weak typeof(self) weakSelf = self;
    header.pillView.onClearTapped = ^{
        [weakSelf resetAllFilters];
    };
    return header;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    K93BookGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"BookGridCell"
                                                                      forIndexPath:indexPath];
    K93ShelfEntry *entry = self.shelfEntries[(NSUInteger)indexPath.item];
    K93Book *lead = entry.leadBook;
    NSString *newPath = lead.filePath ?: @"";
    BOOL samePathAndTheme = ([cell.representedPath isEqualToString:newPath] &&
                             cell.representedThemeMode == self.currentTheme.mode &&
                             cell.coverView.image != nil);
    cell.representedPath = newPath;
    cell.representedThemeMode = self.currentTheme.mode;
    cell.isSeriesStack = (entry.kind != K93ShelfEntryKindBook);
    [cell applyTheme:self.currentTheme];

    cell.titleLabel.text = entry.title;
    cell.formatPill.text = entry.badgeText;
    if (entry.kind == K93ShelfEntryKindBook && lead != nil) {
        cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:lead.format];
    } else {
        cell.formatPill.backgroundColor = self.currentTheme.accentColor;
    }
    cell.progressValue = entry.progress;
    cell.selectionMode = self.isSelectionMode;
    cell.itemSelected = self.isSelectionMode ? [self isEntrySelected:entry] : NO;
    [cell updateSelectionAppearanceWithTheme:self.currentTheme
                               selectedBadge:self.selectedBadgeImage
                             unselectedBadge:self.unselectedBadgeImage];
    [cell setNeedsLayout];

    if (lead != nil) {
        __weak K93BookGridCell *weakCell = cell;
        [self loadCoverForBook:lead
                    targetSize:CGSizeMake(176.0f, 264.0f)
               backgroundColor:self.currentTheme.libraryBackgroundColor
                      intoView:cell.coverView
              preserveExisting:samePathAndTheme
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
    CGFloat w = floorf((float)CGRectGetWidth(collectionView.bounds));
    /* Configurable integer-snapped 2:3 cover grid:
     * Portrait  768: Large=3 (224x378), Standard=4 (162x285), Compact=5 (132x240)
     * Landscape 1024: Large=4 (226x381), Standard=5 (176x306), Compact=6 (150x267) */
    NSInteger cols = [[self class] columnCountForGridDensity:self.gridDensity containerWidth:w];
    CGFloat margin = 24.0f;
    CGFloat gap = 24.0f;
    [self gridSpacingForDensity:self.gridDensity outMargin:&margin outGap:&gap];
    CGFloat pad = margin * 2.0f + gap * (CGFloat)(cols - 1);
    CGFloat cellW = floorf((float)((w - pad) / (CGFloat)cols));
    cellW = MAX(108.0f, cellW);
    CGFloat cellH = floorf((float)(cellW * 1.5f)) + 42.0f;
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
    NSString *newPath = lead.filePath ?: @"";
    BOOL samePathAndTheme = ([cell.representedPath isEqualToString:newPath] &&
                             cell.representedThemeMode == self.currentTheme.mode &&
                             cell.thumbView.image != nil);
    cell.representedPath = newPath;
    cell.representedThemeMode = self.currentTheme.mode;
    cell.isSeriesStack = (entry.kind != K93ShelfEntryKindBook);
    [cell applyTheme:self.currentTheme];

    cell.titleLabel.text = entry.title;
    if (entry.kind == K93ShelfEntryKindBook && lead != nil) {
        NSString *metaDetail = (K93BookFormatIsAudiobook(lead.format) && lead.durationSeconds > 1.0)
            ? K93FormatDurationSeconds(lead.durationSeconds)
            : k93_libFormatFileSize(lead.fileSize);
        cell.subtitleLabel.text = [NSString stringWithFormat:@"%@ | %@ | %@",
                                   (lead.author.length > 0 ? lead.author : @"Unknown Author"),
                                   k93_readingStatusLabel(lead.readingStatus),
                                   metaDetail];
        cell.formatPill.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:lead.format];
    } else {
        cell.subtitleLabel.text = entry.subtitle;
        cell.formatPill.backgroundColor = self.currentTheme.accentColor;
    }
    cell.formatPill.text = entry.badgeText;
    cell.progressValue = entry.progress;
    cell.progressLabel.text = [NSString stringWithFormat:@"%.0f%%", entry.progress * 100.0];
    cell.selectionMode = self.isSelectionMode;
    cell.itemSelected = self.isSelectionMode ? [self isEntrySelected:entry] : NO;
    [cell updateSelectionAppearanceWithTheme:self.currentTheme
                               selectedBadge:self.selectedBadgeImage
                             unselectedBadge:self.unselectedBadgeImage];
    [cell setNeedsLayout];

    if (lead != nil) {
        __weak K93BookListCell *weakCell = cell;
        [self loadCoverForBook:lead
                    targetSize:CGSizeMake(44.0f, 66.0f)
               backgroundColor:self.currentTheme.libraryCardColor
                      intoView:cell.thumbView
              preserveExisting:samePathAndTheme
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
    if (self.isSelectionMode) return NO;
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
            [self confirmDeleteForBook:entry.leadBook
                         fromPresenter:(self.parentViewController ?: self)
                dismissDetailsOnDelete:NO];
        } else if (entry.kind == K93ShelfEntryKindCollection && entry.collectionId > 0) {
            [[K93Database sharedDatabase] deleteCollectionWithId:entry.collectionId];
            [self reloadBooksFromDatabase];
        }
    }
}

@end
