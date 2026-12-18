#import "K93HomeViewController.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93Theme.h"
#import "K93BookCoverGenerator.h"
#import "K93ModuleRegistry.h"
#import "K93OverlayViewController.h"

#import <math.h>

static NSString * const kK93DailyGoalDefaultsKey  = @"K93DailyReadingGoalMinutes";
static NSString * const kK93YearlyGoalDefaultsKey = @"K93YearlyBooksGoalCount";

static NSInteger k93_savedDailyGoalMinutes(void) {
    NSInteger val = [[NSUserDefaults standardUserDefaults] integerForKey:kK93DailyGoalDefaultsKey];
    if (val < 1 || val > 240) return 5; /* Blueprint Section 2.2 default: 5 min/day */
    return val;
}

static NSInteger k93_savedYearlyBooksGoal(void) {
    NSInteger val = [[NSUserDefaults standardUserDefaults] integerForKey:kK93YearlyGoalDefaultsKey];
    if (val < 1 || val > 365) return 3; /* Blueprint Section 2.2 default: 3 books/year */
    return val;
}

static NSString *k93_homeProgressCaption(K93Book *book) {
    if (!book) return @"";
    NSInteger pct = (NSInteger)llround(MAX(0.0, MIN(1.0, book.progress)) * 100.0);
    if (K93BookFormatIsAudiobook(book.format)) {
        if (book.durationSeconds > 1.0 && (book.lastPositionSeconds > 0.5 || book.progress > 0.0)) {
            double rem = MAX(0.0, book.durationSeconds - book.lastPositionSeconds);
            NSInteger remMins = (NSInteger)ceil(rem / 60.0);
            if (book.currentChapter > 0) {
                return [NSString stringWithFormat:@"Ch %ld | %ld min left",
                        (long)(book.currentChapter + 1), (long)remMins];
            }
            return [NSString stringWithFormat:@"%ld%% | %ld min left", (long)pct, (long)remMins];
        }
        if (book.durationSeconds > 1.0) {
            return [NSString stringWithFormat:@"New | %@", K93FormatDurationSeconds(book.durationSeconds)];
        }
        return [NSString stringWithFormat:@"New | %@", K93BookFormatBadgeTitle(book.format)];
    }

    if (book.totalPages > 0 && (book.progress > 0.0 || book.currentPage > 0 || book.lastOpened > 0.0)) {
        NSInteger remPages = MAX(0, book.totalPages - MAX(1, book.currentPage + 1));
        NSInteger estMins = (remPages > 0) ? MAX(1, (NSInteger)llround((double)remPages * 1.4)) : 0;
        if (estMins > 0) {
            return [NSString stringWithFormat:@"%ld%% | %ld min left", (long)pct, (long)estMins];
        }
        return [NSString stringWithFormat:@"%ld%% | Finished", (long)pct];
    }
    if (book.progress > 0.0) {
        return [NSString stringWithFormat:@"%ld%% read", (long)pct];
    }
    return [NSString stringWithFormat:@"New | %@", K93BookFormatBadgeTitle(book.format)];
}

#pragma mark - 180-Degree Semi-Circle Reading Goals Arc View (r = 96, strokeWidth = 14, 206x110)

@interface K93ReadingGoalArcView : UIView
@property (nonatomic, assign) double progress; /* 0.0 .. 1.0 */
@property (nonatomic, strong) UIColor *trackColor;
@property (nonatomic, strong) UIColor *fillColor;
@property (nonatomic, strong) UIColor *surfaceColor;
@end

@implementation K93ReadingGoalArcView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;
        self.contentMode = UIViewContentModeRedraw;
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (void)setProgress:(double)progress {
    double clamped = fmax(0.0, fmin(1.0, progress));
    if (fabs(_progress - clamped) < 0.001) return;
    _progress = clamped;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    UIColor *bg = self.surfaceColor ?: [UIColor whiteColor];
    [bg setFill];
    CGContextFillRect(ctx, rect);

    /* Exact Blueprint Section 3.1 geometry: arcBox = 206x110, r = 96, strokeWidth = 14, round caps */
    CGPoint center = CGPointMake(103.0f, 103.0f);
    CGFloat radius = 96.0f;
    CGFloat strokeW = 14.0f;

    UIBezierPath *trackPath = [UIBezierPath bezierPathWithArcCenter:center
                                                             radius:radius
                                                         startAngle:(CGFloat)M_PI
                                                           endAngle:(CGFloat)(2.0 * M_PI)
                                                          clockwise:YES];
    trackPath.lineWidth = strokeW;
    trackPath.lineCapStyle = kCGLineCapRound;
    [(self.trackColor ?: [UIColor lightGrayColor]) setStroke];
    [trackPath stroke];

    if (self.progress > 0.005) {
        CGFloat endAngle = (CGFloat)(M_PI + M_PI * fmax(0.02, fmin(1.0, self.progress)));
        UIBezierPath *fillPath = [UIBezierPath bezierPathWithArcCenter:center
                                                                radius:radius
                                                            startAngle:(CGFloat)M_PI
                                                              endAngle:endAngle
                                                             clockwise:YES];
        fillPath.lineWidth = strokeW;
        fillPath.lineCapStyle = kCGLineCapRound;
        [(self.fillColor ?: [UIColor blueColor]) setStroke];
        [fillPath stroke];
    }
}

@end

#pragma mark - Flat Continue Card View (229x92 Port / 232x92 Land, Zero Glass on Content)

@interface K93HomeContinueCard : UIControl
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, copy) NSString *representedPath;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, assign) double progressValue;
- (void)configureWithBook:(K93Book *)book theme:(K93Theme *)theme;
@end

@implementation K93HomeContinueCard

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = NO;
        self.layer.cornerRadius = 12.0f;
        self.layer.borderWidth = 1.0f;
        self.clipsToBounds = NO; /* Never clipsToBounds + cornerRadius > 0 */

        _coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES; /* cornerRadius = 0 => hardware scissor rect */
        _coverView.layer.cornerRadius = 0.0f;
        _coverView.opaque = YES;
        _coverView.userInteractionEnabled = NO;
        [self addSubview:_coverView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0f] ?: [UIFont boldSystemFontOfSize:13.0f];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];

        _metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _metaLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.opaque = YES;
        _metaLabel.userInteractionEnabled = NO;
        [self addSubview:_metaLabel];

        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.opaque = YES;
        _progressTrack.userInteractionEnabled = NO;
        [self addSubview:_progressTrack];

        _progressFill = [[UIView alloc] initWithFrame:CGRectZero];
        _progressFill.opaque = YES;
        _progressFill.userInteractionEnabled = NO;
        [_progressTrack addSubview:_progressFill];

        _progressLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _progressLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
        _progressLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _progressLabel.opaque = YES;
        _progressLabel.userInteractionEnabled = NO;
        [self addSubview:_progressLabel];
    }
    return self;
}

- (void)configureWithBook:(K93Book *)book theme:(K93Theme *)theme {
    self.book = book;
    self.representedPath = book.filePath ?: @"";
    self.progressValue = MAX(0.0, MIN(1.0, book.progress));

    UIColor *cardBg = theme.libraryCardColor;
    self.backgroundColor = cardBg;
    self.layer.borderColor = theme.hairlineColor.CGColor;
    self.coverView.backgroundColor = cardBg;

    self.titleLabel.backgroundColor = cardBg;
    self.titleLabel.textColor = theme.inkColor;
    self.titleLabel.text = book.title.length > 0 ? book.title : book.fileName;

    self.metaLabel.backgroundColor = cardBg;
    self.metaLabel.textColor = theme.mutedColor;
    NSString *authorOrFmt = book.author.length > 0 ? book.author : K93BookFormatBadgeTitle(book.format);
    self.metaLabel.text = authorOrFmt;

    self.progressTrack.backgroundColor = theme.progressTrackColor;
    self.progressFill.backgroundColor = theme.accentColor;

    self.progressLabel.backgroundColor = cardBg;
    self.progressLabel.textColor = theme.mutedColor;
    self.progressLabel.text = k93_homeProgressCaption(book);

    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.bounds));
    if (w < 60.0f || h < 40.0f) return;

    /* 52x76 thumbnail inside 8 px inset */
    self.coverView.frame = CGRectMake(8.0f, 8.0f, 52.0f, 76.0f);
    CGFloat tx = 68.0f;
    CGFloat tw = MAX(40.0f, w - tx - 8.0f);
    self.titleLabel.frame = CGRectMake(tx, 7.0f, tw, 32.0f);
    self.metaLabel.frame = CGRectMake(tx, 41.0f, tw, 15.0f);
    self.progressTrack.frame = CGRectMake(tx, 61.0f, tw, 3.0f);
    CGFloat fillW = (self.progressValue > 0.0) ? MAX(3.0f, floorf((float)(tw * self.progressValue))) : 0.0f;
    self.progressFill.frame = CGRectMake(0.0f, 0.0f, MIN(tw, fillW), 3.0f);
    self.progressLabel.frame = CGRectMake(tx, 69.0f, tw, 15.0f);
}

@end

#pragma mark - Flat Recently Added Shelf Card (116x174 cover + title/author)

@interface K93HomeRecentCard : UIControl
@property (nonatomic, strong) K93Book *book;
@property (nonatomic, copy) NSString *representedPath;
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
- (void)configureWithBook:(K93Book *)book theme:(K93Theme *)theme;
@end

@implementation K93HomeRecentCard

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;

        _coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES; /* cornerRadius == 0 => hardware scissor rect */
        _coverView.layer.cornerRadius = 0.0f;
        _coverView.opaque = YES;
        _coverView.userInteractionEnabled = NO;
        [self addSubview:_coverView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0f] ?: [UIFont boldSystemFontOfSize:13.0f];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.opaque = YES;
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];

        _authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _authorLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
        _authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _authorLabel.opaque = YES;
        _authorLabel.userInteractionEnabled = NO;
        [self addSubview:_authorLabel];
    }
    return self;
}

- (void)configureWithBook:(K93Book *)book theme:(K93Theme *)theme {
    self.book = book;
    self.representedPath = book.filePath ?: @"";
    UIColor *bg = theme.libraryBackgroundColor;
    self.backgroundColor = bg;
    self.coverView.backgroundColor = bg;
    self.titleLabel.backgroundColor = bg;
    self.titleLabel.textColor = theme.inkColor;
    self.titleLabel.text = book.title.length > 0 ? book.title : book.fileName;
    self.authorLabel.backgroundColor = bg;
    self.authorLabel.textColor = theme.mutedColor;
    self.authorLabel.text = book.author.length > 0 ? book.author : K93BookFormatBadgeTitle(book.format);
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.bounds));
    self.coverView.frame = CGRectMake(0.0f, 0.0f, w, 174.0f);
    self.titleLabel.frame = CGRectMake(0.0f, 178.0f, w, 32.0f);
    self.authorLabel.frame = CGRectMake(0.0f, 211.0f, w, 14.0f);
}

@end

#pragma mark - K93HomeViewController

@interface K93HomeViewController ()

@property (nonatomic, strong) K93Theme *currentTheme;
@property (nonatomic, assign, readwrite) NSInteger dailyGoalMinutes;
@property (nonatomic, assign, readwrite) NSInteger yearlyBooksGoal;
@property (nonatomic, strong, nullable) K93ReadingStatsSummary *statsSummary;
@property (nonatomic, copy) NSArray<K93Book *> *continueBooks;
@property (nonatomic, copy) NSArray<K93Book *> *finishedBooks;
@property (nonatomic, copy) NSArray<K93Book *> *recentBooks;
@property (nonatomic, assign) CGFloat lastLayoutWidth;
@property (nonatomic, strong) dispatch_queue_t coverGenQueue;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UILabel *screenTitleLabel;

/* Continue section */
@property (nonatomic, strong) UILabel *continueHeadingLabel;
@property (nonatomic, strong) UIScrollView *continueScrollView;
@property (nonatomic, strong) NSMutableArray<K93HomeContinueCard *> *continueCards;
@property (nonatomic, strong) UILabel *continueEmptyLabel;

/* Reading Goals section (180 px flat card) */
@property (nonatomic, strong) UILabel *goalsHeadingLabel;
@property (nonatomic, strong) UIView *goalsCard;
@property (nonatomic, strong) UIControl *arcTouchControl;
@property (nonatomic, strong) K93ReadingGoalArcView *arcView;
@property (nonatomic, strong) UILabel *todayCaptionLabel;
@property (nonatomic, strong) UILabel *todayMinutesLabel;
@property (nonatomic, strong) UILabel *dailyGoalSubLabel;
@property (nonatomic, strong) UILabel *streakBadgeLabel;
@property (nonatomic, strong) UIView *goalsVerticalDivider;
@property (nonatomic, strong) UILabel *yearlyHeadingLabel;
@property (nonatomic, strong) UIButton *editGoalsButton;
@property (nonatomic, strong) UIScrollView *yearlySlotsScrollView;

/* Recently Added section */
@property (nonatomic, strong) UILabel *recentHeadingLabel;
@property (nonatomic, strong) UIScrollView *recentScrollView;
@property (nonatomic, strong) NSMutableArray<K93HomeRecentCard *> *recentCards;
@property (nonatomic, strong) UILabel *recentEmptyLabel;

@end

@implementation K93HomeViewController

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _currentTheme = [K93Theme currentGlobalTheme];
        _dailyGoalMinutes = k93_savedDailyGoalMinutes();
        _yearlyBooksGoal = k93_savedYearlyBooksGoal();
        _continueBooks = @[];
        _finishedBooks = @[];
        _recentBooks = @[];
        _continueCards = [NSMutableArray array];
        _recentCards = [NSMutableArray array];
        _coverGenQueue = dispatch_queue_create("org.olekkut.k93reader.home.covergen", DISPATCH_QUEUE_CONCURRENT);
        self.title = @"Home";
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSString *)leftPillTitle {
    return [NSString stringWithFormat:@"Goal %ldm", (long)self.dailyGoalMinutes];
}

- (void)setBottomContentInset:(CGFloat)bottomContentInset {
    if (fabs(_bottomContentInset - bottomContentInset) < 0.5) return;
    _bottomContentInset = bottomContentInset;
    if (self.isViewLoaded) {
        [self updateScrollInsets];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.automaticallyAdjustsScrollViewInsets = NO;

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.scrollView.opaque = YES;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.screenTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.screenTitleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:26.0f] ?: [UIFont boldSystemFontOfSize:26.0f];
    self.screenTitleLabel.text = @"Home";
    self.screenTitleLabel.opaque = YES;
    [self.scrollView addSubview:self.screenTitleLabel];

    /* Continue Section */
    self.continueHeadingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.continueHeadingLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:18.0f] ?: [UIFont boldSystemFontOfSize:18.0f];
    self.continueHeadingLabel.text = @"Continue";
    self.continueHeadingLabel.opaque = YES;
    [self.scrollView addSubview:self.continueHeadingLabel];

    self.continueScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.continueScrollView.showsHorizontalScrollIndicator = NO;
    self.continueScrollView.showsVerticalScrollIndicator = NO;
    self.continueScrollView.alwaysBounceHorizontal = YES;
    [self.scrollView addSubview:self.continueScrollView];

    self.continueEmptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.continueEmptyLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    self.continueEmptyLabel.text = @"Open any book or audiobook from Library to resume here.";
    self.continueEmptyLabel.hidden = YES;
    [self.scrollView addSubview:self.continueEmptyLabel];

    /* Reading Goals Section */
    self.goalsHeadingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.goalsHeadingLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:18.0f] ?: [UIFont boldSystemFontOfSize:18.0f];
    self.goalsHeadingLabel.text = @"Reading Goals";
    self.goalsHeadingLabel.opaque = YES;
    [self.scrollView addSubview:self.goalsHeadingLabel];

    self.goalsCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.goalsCard.layer.cornerRadius = 12.0f;
    self.goalsCard.layer.borderWidth = 1.0f;
    self.goalsCard.clipsToBounds = NO; /* Flat content card, zero FBO mask */
    [self.scrollView addSubview:self.goalsCard];

    self.arcTouchControl = [[UIControl alloc] initWithFrame:CGRectZero];
    [self.arcTouchControl addTarget:self action:@selector(presentDailyGoalPicker) forControlEvents:UIControlEventTouchUpInside];
    self.arcTouchControl.accessibilityLabel = @"Edit Daily Reading Goal";
    [self.goalsCard addSubview:self.arcTouchControl];

    self.arcView = [[K93ReadingGoalArcView alloc] initWithFrame:CGRectZero];
    [self.arcTouchControl addSubview:self.arcView];

    self.todayCaptionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.todayCaptionLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
    self.todayCaptionLabel.textAlignment = NSTextAlignmentCenter;
    self.todayCaptionLabel.text = @"Today's Reading";
    self.todayCaptionLabel.userInteractionEnabled = NO;
    [self.arcTouchControl addSubview:self.todayCaptionLabel];

    self.todayMinutesLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.todayMinutesLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:30.0f] ?: [UIFont boldSystemFontOfSize:30.0f];
    self.todayMinutesLabel.textAlignment = NSTextAlignmentCenter;
    self.todayMinutesLabel.userInteractionEnabled = NO;
    [self.arcTouchControl addSubview:self.todayMinutesLabel];

    self.dailyGoalSubLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.dailyGoalSubLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
    self.dailyGoalSubLabel.textAlignment = NSTextAlignmentCenter;
    self.dailyGoalSubLabel.userInteractionEnabled = NO;
    [self.arcTouchControl addSubview:self.dailyGoalSubLabel];

    self.streakBadgeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.streakBadgeLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:12.0f] ?: [UIFont systemFontOfSize:12.0f];
    self.streakBadgeLabel.textAlignment = NSTextAlignmentCenter;
    self.streakBadgeLabel.layer.cornerRadius = 11.0f;
    self.streakBadgeLabel.layer.borderWidth = 1.0f;
    self.streakBadgeLabel.clipsToBounds = NO;
    self.streakBadgeLabel.userInteractionEnabled = NO;
    [self.arcTouchControl addSubview:self.streakBadgeLabel];

    self.goalsVerticalDivider = [[UIView alloc] initWithFrame:CGRectZero];
    self.goalsVerticalDivider.opaque = YES;
    [self.goalsCard addSubview:self.goalsVerticalDivider];

    self.yearlyHeadingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.yearlyHeadingLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:14.0f] ?: [UIFont boldSystemFontOfSize:14.0f];
    self.yearlyHeadingLabel.text = @"Books Read This Year";
    [self.goalsCard addSubview:self.yearlyHeadingLabel];

    self.editGoalsButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.editGoalsButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0f] ?: [UIFont systemFontOfSize:13.0f];
    self.editGoalsButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    [self.editGoalsButton addTarget:self action:@selector(presentYearlyBookGoalPicker) forControlEvents:UIControlEventTouchUpInside];
    [self.goalsCard addSubview:self.editGoalsButton];

    self.yearlySlotsScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.yearlySlotsScrollView.showsHorizontalScrollIndicator = NO;
    self.yearlySlotsScrollView.showsVerticalScrollIndicator = NO;
    self.yearlySlotsScrollView.alwaysBounceHorizontal = YES;
    [self.goalsCard addSubview:self.yearlySlotsScrollView];

    /* Recently Added Section */
    self.recentHeadingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.recentHeadingLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:18.0f] ?: [UIFont boldSystemFontOfSize:18.0f];
    self.recentHeadingLabel.text = @"Recently Added";
    self.recentHeadingLabel.opaque = YES;
    [self.scrollView addSubview:self.recentHeadingLabel];

    self.recentScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.recentScrollView.showsHorizontalScrollIndicator = NO;
    self.recentScrollView.showsVerticalScrollIndicator = NO;
    self.recentScrollView.alwaysBounceHorizontal = YES;
    [self.scrollView addSubview:self.recentScrollView];

    self.recentEmptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.recentEmptyLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    self.recentEmptyLabel.text = @"Add books via Discover or Web Server to populate Recently Added.";
    self.recentEmptyLabel.hidden = YES;
    [self.scrollView addSubview:self.recentEmptyLabel];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleDataOrThemeNotification:)
                                                 name:K93LibraryDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleThemeNotification:)
                                                 name:K93ThemeDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleDataOrThemeNotification:)
                                                 name:K93ModuleRegistryDidChangeNotification
                                               object:nil];

    [self applyTheme:self.currentTheme];
    [self updateScrollInsets];
    [self reloadHomeData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    K93Theme *latest = [K93Theme currentGlobalTheme];
    if (latest.mode != self.currentTheme.mode) {
        [self applyTheme:latest];
    }
    [self reloadHomeData];
}

- (void)updateScrollInsets {
    UIEdgeInsets inset = UIEdgeInsetsMake(84.0f, 0.0f, 24.0f + self.bottomContentInset, 0.0f);
    if (fabs(self.scrollView.contentInset.top - inset.top) > 0.5 ||
        fabs(self.scrollView.contentInset.bottom - inset.bottom) > 0.5) {
        self.scrollView.contentInset = inset;
        self.scrollView.scrollIndicatorInsets = inset;
    }
}

- (void)handleThemeNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self applyTheme:[K93Theme currentGlobalTheme]];
        [self reloadHomeData];
    });
}

- (void)handleDataOrThemeNotification:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadHomeData];
    });
}

- (void)applyTheme:(K93Theme *)theme {
    self.currentTheme = theme ?: [K93Theme currentGlobalTheme];
    UIColor *bg = self.currentTheme.libraryBackgroundColor;
    UIColor *cardBg = self.currentTheme.libraryCardColor;

    self.view.backgroundColor = bg;
    self.scrollView.backgroundColor = bg;
    self.screenTitleLabel.backgroundColor = bg;
    self.screenTitleLabel.textColor = self.currentTheme.inkColor;

    self.continueHeadingLabel.backgroundColor = bg;
    self.continueHeadingLabel.textColor = self.currentTheme.inkColor;
    self.continueEmptyLabel.textColor = self.currentTheme.mutedColor;

    self.goalsHeadingLabel.backgroundColor = bg;
    self.goalsHeadingLabel.textColor = self.currentTheme.inkColor;
    self.goalsCard.backgroundColor = cardBg;
    self.goalsCard.layer.borderColor = self.currentTheme.hairlineColor.CGColor;

    self.arcView.surfaceColor = cardBg;
    self.arcView.trackColor = self.currentTheme.progressTrackColor;
    self.arcView.fillColor = self.currentTheme.accentColor;
    [self.arcView setNeedsDisplay];

    self.todayCaptionLabel.textColor = self.currentTheme.mutedColor;
    self.todayMinutesLabel.textColor = self.currentTheme.inkColor;
    self.dailyGoalSubLabel.textColor = self.currentTheme.mutedColor;
    self.streakBadgeLabel.backgroundColor = self.currentTheme.libraryChipBackgroundColor;
    self.streakBadgeLabel.textColor = self.currentTheme.inkColor;
    self.streakBadgeLabel.layer.borderColor = self.currentTheme.hairlineColor.CGColor;

    self.goalsVerticalDivider.backgroundColor = self.currentTheme.hairlineColor;
    self.yearlyHeadingLabel.textColor = self.currentTheme.inkColor;
    [self.editGoalsButton setTitleColor:self.currentTheme.accentColor forState:UIControlStateNormal];

    self.recentHeadingLabel.backgroundColor = bg;
    self.recentHeadingLabel.textColor = self.currentTheme.inkColor;
    self.recentEmptyLabel.textColor = self.currentTheme.mutedColor;
}

#pragma mark - Data Loading

- (void)reloadHomeData {
    self.dailyGoalMinutes = k93_savedDailyGoalMinutes();
    self.yearlyBooksGoal = k93_savedYearlyBooksGoal();

    K93LibraryManager *mgr = [K93LibraryManager sharedManager];
    K93Database *db = [K93Database sharedDatabase];
    NSArray<K93Book *> *allRecent = [mgr booksSortedBy:K93SortOrderRecent searchQuery:@""] ?: @[];

    /* Continue carousel: recently opened first, fallback to recent items */
    NSMutableArray<K93Book *> *opened = [NSMutableArray array];
    NSMutableArray<K93Book *> *finished = [NSMutableArray array];
    for (K93Book *b in allRecent) {
        if (b.lastOpened > 0.0 || b.progress > 0.0) {
            [opened addObject:b];
        }
        if (b.readingStatus == K93ReadingStatusFinished) {
            [finished addObject:b];
        }
    }
    [opened sortUsingComparator:^NSComparisonResult(K93Book *a, K93Book *b) {
        if (a.lastOpened > b.lastOpened) return NSOrderedAscending;
        if (a.lastOpened < b.lastOpened) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    NSMutableArray<K93Book *> *cont = [NSMutableArray arrayWithCapacity:8];
    for (K93Book *b in opened) {
        [cont addObject:b];
        if (cont.count == 8) break;
    }
    if (cont.count < 4) {
        for (K93Book *b in allRecent) {
            BOOL exists = NO;
            for (K93Book *c in cont) {
                if (c.bookId == b.bookId) { exists = YES; break; }
            }
            if (!exists) {
                [cont addObject:b];
                if (cont.count == 8) break;
            }
        }
    }
    self.continueBooks = cont;
    self.finishedBooks = finished;

    /* Recently Added: sort by addedAt DESC */
    NSArray<K93Book *> *byAdded = [allRecent sortedArrayUsingComparator:^NSComparisonResult(K93Book *a, K93Book *b) {
        if (a.addedAt > b.addedAt) return NSOrderedAscending;
        if (a.addedAt < b.addedAt) return NSOrderedDescending;
        return (a.bookId > b.bookId) ? NSOrderedAscending : NSOrderedDescending;
    }];
    self.recentBooks = (byAdded.count > 12) ? [byAdded subarrayWithRange:NSMakeRange(0, 12)] : byAdded;

    /* Query live SQLite v6 reading stats (page_stat_data: book_id, page, start_ts, duration_s, total_pages) */
    self.statsSummary = [db readingStatsSummary];

    [self rebuildContinueCards];
    [self updateReadingGoalsUI];
    [self rebuildRecentCards];
    [self.view setNeedsLayout];

    if (self.onShellStateChanged) {
        self.onShellStateChanged();
    }
}

- (void)loadHomeCoverForBook:(K93Book *)book
                  targetSize:(CGSize)size
             backgroundColor:(UIColor *)bgColor
                    intoView:(UIImageView *)imageView
               pathValidator:(BOOL (^)(NSString *path))validator {
    if (!book || !imageView) return;
    NSString *targetPath = [book.filePath copy] ?: @"";
    K93LibraryManager *mgr = [K93LibraryManager sharedManager];

    UIImage *cached = [mgr cachedCoverImageForBook:book backgroundColor:bgColor cornerRadius:4.0f];
    if (cached) {
        imageView.image = cached;
        return;
    }

    UIImage *cachedGen = [[K93BookCoverGenerator sharedGenerator] cachedCoverImageForBook:book size:size];
    if (cachedGen) {
        imageView.image = [K93LibraryManager preclipImage:cachedGen toSize:size backgroundColor:bgColor cornerRadius:4.0f];
        if ([mgr isKnownCoverMissForBook:book]) return;
    }

    __weak typeof(self) weakSelf = self;
    __weak UIImageView *weakIV = imageView;
    [mgr coverImageForBook:book
                targetSize:size
           backgroundColor:bgColor
              cornerRadius:4.0f
                completion:^(UIImage * _Nullable img) {
        if (img) {
            UIImageView *iv = weakIV;
            if (iv && validator && validator(targetPath)) {
                iv.image = img;
            }
            return;
        }
        if (cachedGen) return;
        dispatch_queue_t q = weakSelf.coverGenQueue;
        if (!q) return;
        dispatch_async(q, ^{
            UIImage *gen = [[K93BookCoverGenerator sharedGenerator] coverImageForBook:book size:size];
            UIImage *clipped = gen ? [K93LibraryManager preclipImage:gen toSize:size backgroundColor:bgColor cornerRadius:4.0f] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                UIImageView *iv = weakIV;
                if (iv && validator && validator(targetPath)) {
                    iv.image = clipped;
                }
            });
        });
    }];
}

- (void)rebuildContinueCards {
    for (UIView *v in self.continueCards) {
        [v removeFromSuperview];
    }
    [self.continueCards removeAllObjects];

    self.continueEmptyLabel.hidden = (self.continueBooks.count > 0);
    self.continueScrollView.hidden = (self.continueBooks.count == 0);

    for (NSUInteger i = 0; i < self.continueBooks.count; i++) {
        K93Book *book = self.continueBooks[i];
        K93HomeContinueCard *card = [[K93HomeContinueCard alloc] initWithFrame:CGRectZero];
        card.tag = (NSInteger)i;
        [card configureWithBook:book theme:self.currentTheme];
        [card addTarget:self action:@selector(handleContinueCardTap:) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleContinueCardLongPress:)];
        lp.minimumPressDuration = 0.35;
        [card addGestureRecognizer:lp];

        [self.continueScrollView addSubview:card];
        [self.continueCards addObject:card];

        __weak K93HomeContinueCard *weakCard = card;
        [self loadHomeCoverForBook:book
                        targetSize:CGSizeMake(52.0f, 76.0f)
                   backgroundColor:self.currentTheme.libraryCardColor
                          intoView:card.coverView
                     pathValidator:^BOOL(NSString *path) {
                         return [weakCard.representedPath isEqualToString:path];
                     }];
    }
}

- (void)updateReadingGoalsUI {
    K93ReadingStatsSummary *rs = self.statsSummary;
    double todayMins = rs ? rs.todayMinutes : 0.0;
    NSInteger todayWhole = (NSInteger)llround(todayMins);
    NSInteger streak = rs ? rs.currentStreakDays : 0;

    double frac = (self.dailyGoalMinutes > 0) ? (todayMins / (double)self.dailyGoalMinutes) : 0.0;
    self.arcView.progress = fmax(0.0, fmin(1.0, frac));
    [self.arcView setNeedsDisplay];

    if (rs && rs.todaySeconds > 0 && rs.todaySeconds < 60) {
        self.todayMinutesLabel.text = @"<1m";
    } else {
        self.todayMinutesLabel.text = [NSString stringWithFormat:@"%ldm", (long)todayWhole];
    }
    self.dailyGoalSubLabel.text = [NSString stringWithFormat:@"of %ld min goal", (long)self.dailyGoalMinutes];
    self.streakBadgeLabel.text = [NSString stringWithFormat:@"%ld Day Streak", (long)streak];

    NSInteger finishedCount = (NSInteger)self.finishedBooks.count;
    if (rs && rs.booksFinished > finishedCount) {
        finishedCount = rs.booksFinished;
    }
    [self.editGoalsButton setTitle:[NSString stringWithFormat:@"%ld of %ld | Edit",
                                    (long)finishedCount, (long)self.yearlyBooksGoal]
                          forState:UIControlStateNormal];

    /* Rebuild horizontal 56x84 finished book slots + numbered empty slots */
    for (UIView *sub in [self.yearlySlotsScrollView.subviews copy]) {
        [sub removeFromSuperview];
    }

    NSInteger totalSlots = MAX(self.yearlyBooksGoal, (NSInteger)self.finishedBooks.count);
    if (totalSlots > 24) totalSlots = 24;
    CGFloat slotW = 56.0f;
    CGFloat slotH = 84.0f;
    CGFloat gap = 12.0f;
    CGFloat x = 0.0f;

    for (NSInteger i = 0; i < totalSlots; i++) {
        if ((NSUInteger)i < self.finishedBooks.count) {
            K93Book *fb = self.finishedBooks[(NSUInteger)i];
            UIControl *slot = [[UIControl alloc] initWithFrame:CGRectMake(x, 0.0f, slotW, slotH + 18.0f)];
            slot.tag = i;
            [slot addTarget:self action:@selector(handleFinishedSlotTap:) forControlEvents:UIControlEventTouchUpInside];

            UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, slotW, slotH)];
            iv.contentMode = UIViewContentModeScaleAspectFill;
            iv.clipsToBounds = YES;
            iv.layer.cornerRadius = 0.0f;
            iv.opaque = YES;
            iv.backgroundColor = self.currentTheme.libraryCardColor;
            iv.userInteractionEnabled = NO;
            [slot addSubview:iv];

            UILabel *cap = [[UILabel alloc] initWithFrame:CGRectMake(0.0f, slotH + 3.0f, slotW, 14.0f)];
            cap.font = [UIFont fontWithName:@"HelveticaNeue" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
            cap.textColor = self.currentTheme.mutedColor;
            cap.textAlignment = NSTextAlignmentCenter;
            cap.text = fb.title.length > 0 ? fb.title : fb.fileName;
            cap.userInteractionEnabled = NO;
            [slot addSubview:cap];

            [self.yearlySlotsScrollView addSubview:slot];

            NSString *expectedPath = [fb.filePath copy] ?: @"";
            [self loadHomeCoverForBook:fb
                            targetSize:CGSizeMake(slotW, slotH)
                       backgroundColor:self.currentTheme.libraryCardColor
                              intoView:iv
                         pathValidator:^BOOL(NSString *path) {
                             return [expectedPath isEqualToString:path];
                         }];
        } else {
            UIView *emptySlot = [[UIView alloc] initWithFrame:CGRectMake(x, 0.0f, slotW, slotH)];
            emptySlot.backgroundColor = self.currentTheme.libraryBackgroundColor;
            emptySlot.layer.borderWidth = 1.0f;
            emptySlot.layer.borderColor = self.currentTheme.hairlineColor.CGColor;
            emptySlot.layer.cornerRadius = 4.0f;
            emptySlot.clipsToBounds = NO;

            UILabel *numLbl = [[UILabel alloc] initWithFrame:emptySlot.bounds];
            numLbl.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
            numLbl.textColor = self.currentTheme.mutedColor;
            numLbl.textAlignment = NSTextAlignmentCenter;
            numLbl.text = [NSString stringWithFormat:@"%ld", (long)(i + 1)];
            [emptySlot addSubview:numLbl];

            [self.yearlySlotsScrollView addSubview:emptySlot];
        }
        x += slotW + gap;
    }

    self.yearlySlotsScrollView.contentSize = CGSizeMake(MAX(x, 120.0f), slotH + 18.0f);
}

- (void)rebuildRecentCards {
    for (UIView *v in self.recentCards) {
        [v removeFromSuperview];
    }
    [self.recentCards removeAllObjects];

    self.recentEmptyLabel.hidden = (self.recentBooks.count > 0);
    self.recentScrollView.hidden = (self.recentBooks.count == 0);

    for (NSUInteger i = 0; i < self.recentBooks.count; i++) {
        K93Book *book = self.recentBooks[i];
        K93HomeRecentCard *card = [[K93HomeRecentCard alloc] initWithFrame:CGRectZero];
        card.tag = (NSInteger)i;
        [card configureWithBook:book theme:self.currentTheme];
        [card addTarget:self action:@selector(handleRecentCardTap:) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleRecentCardLongPress:)];
        lp.minimumPressDuration = 0.35;
        [card addGestureRecognizer:lp];

        [self.recentScrollView addSubview:card];
        [self.recentCards addObject:card];

        __weak K93HomeRecentCard *weakCard = card;
        [self loadHomeCoverForBook:book
                        targetSize:CGSizeMake(116.0f, 174.0f)
                   backgroundColor:self.currentTheme.libraryBackgroundColor
                          intoView:card.coverView
                     pathValidator:^BOOL(NSString *path) {
                         return [weakCard.representedPath isEqualToString:path];
                     }];
    }
}

#pragma mark - Integer-Snapped Layout

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.view.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.view.bounds));
    if (w < 100.0f || h < 100.0f) return;

    self.scrollView.frame = CGRectMake(0.0f, 0.0f, w, h);
    [self updateScrollInsets];

    CGFloat m = 24.0f;
    CGFloat contentW = w - m * 2.0f;
    CGFloat y = 4.0f;

    /* Screen Title */
    self.screenTitleLabel.frame = CGRectMake(m, y, contentW, 32.0f);
    y += 46.0f;

    /* Continue Section */
    self.continueHeadingLabel.frame = CGRectMake(m, y, contentW, 24.0f);
    y += 34.0f;

    CGFloat contH = 92.0f;
    self.continueScrollView.frame = CGRectMake(0.0f, y, w, contH);
    self.continueEmptyLabel.frame = CGRectMake(m, y, contentW, 44.0f);

    /* Exact Blueprint Section 3.1: 229x92 Portrait (3 visible) / 232x92 Landscape (4 visible), g = 16 */
    CGFloat cardW = (w >= 900.0f) ? 232.0f : 229.0f;
    CGFloat gap = 16.0f;
    CGFloat cx = m;
    for (K93HomeContinueCard *card in self.continueCards) {
        card.frame = CGRectMake(cx, 0.0f, cardW, contH);
        cx += cardW + gap;
    }
    self.continueScrollView.contentSize = CGSizeMake(MAX(w, cx - gap + m), contH);
    y += contH + 26.0f;

    /* Reading Goals Section (180 px card) */
    self.goalsHeadingLabel.frame = CGRectMake(m, y, contentW, 24.0f);
    y += 34.0f;

    CGFloat goalsH = 180.0f;
    self.goalsCard.frame = CGRectMake(m, y, contentW, goalsH);

    CGFloat leftW = 246.0f;
    self.arcTouchControl.frame = CGRectMake(0.0f, 0.0f, leftW, goalsH);
    CGFloat arcX = floorf((float)((leftW - 206.0f) * 0.5f));
    self.arcView.frame = CGRectMake(arcX, 16.0f, 206.0f, 110.0f);
    self.todayCaptionLabel.frame = CGRectMake(arcX + 24.0f, 48.0f, 158.0f, 14.0f);
    self.todayMinutesLabel.frame = CGRectMake(arcX + 20.0f, 64.0f, 166.0f, 34.0f);
    self.dailyGoalSubLabel.frame = CGRectMake(arcX + 20.0f, 100.0f, 166.0f, 14.0f);

    CGFloat streakW = 132.0f;
    self.streakBadgeLabel.frame = CGRectMake(floorf((float)((leftW - streakW) * 0.5f)), 138.0f, streakW, 24.0f);

    self.goalsVerticalDivider.frame = CGRectMake(leftW, 18.0f, 1.0f, goalsH - 36.0f);

    CGFloat rightX = leftW + 20.0f;
    CGFloat rightW = MAX(140.0f, contentW - rightX - 18.0f);
    CGFloat editW = 120.0f;
    self.yearlyHeadingLabel.frame = CGRectMake(rightX, 14.0f, MAX(80.0f, rightW - editW - 8.0f), 24.0f);
    self.editGoalsButton.frame = CGRectMake(rightX + rightW - editW, 4.0f, editW, 44.0f);
    self.yearlySlotsScrollView.frame = CGRectMake(rightX, 54.0f, rightW, 106.0f);

    y += goalsH + 26.0f;

    /* Recently Added Section */
    self.recentHeadingLabel.frame = CGRectMake(m, y, contentW, 24.0f);
    y += 34.0f;

    CGFloat recCardW = 116.0f;
    CGFloat recCardH = 228.0f;
    self.recentScrollView.frame = CGRectMake(0.0f, y, w, recCardH);
    self.recentEmptyLabel.frame = CGRectMake(m, y, contentW, 44.0f);
    CGFloat rx = m;
    for (K93HomeRecentCard *card in self.recentCards) {
        card.frame = CGRectMake(rx, 0.0f, recCardW, recCardH);
        rx += recCardW + 18.0f;
    }
    self.recentScrollView.contentSize = CGSizeMake(MAX(w, rx - 18.0f + m), recCardH);

    y += recCardH + 20.0f;
    self.scrollView.contentSize = CGSizeMake(w, y);
    self.lastLayoutWidth = w;
}

#pragma mark - Actions

- (void)presentYearlyBookGoalPicker {
    __weak typeof(self) weakSelf = self;
    [K93ThemedNumberPickerController presentNumberPickerFrom:(self.parentViewController ?: self)
                                                       title:@"Books Read This Year"
                                                     message:@"Choose your annual reading target (1 to 365 books)."
                                                minimumValue:1
                                                maximumValue:365
                                                initialValue:self.yearlyBooksGoal
                                                 stepperStep:1
                                                   unitLabel:@"books"
                                                confirmTitle:@"Save"
                                                       theme:self.currentTheme
                                                   onConfirm:^(NSInteger value) {
        NSInteger y = MAX(1, MIN(365, value));
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setInteger:y forKey:kK93YearlyGoalDefaultsKey];
        [ud synchronize];
        [weakSelf reloadHomeData];
    }];
}

- (void)presentDailyGoalPicker {
    __weak typeof(self) weakSelf = self;
    [K93ThemedNumberPickerController presentNumberPickerFrom:(self.parentViewController ?: self)
                                                       title:@"Daily Reading Goal"
                                                     message:@"Choose your daily target (1 to 240 minutes)."
                                                minimumValue:1
                                                maximumValue:240
                                                initialValue:self.dailyGoalMinutes
                                                 stepperStep:5
                                                   unitLabel:@"minutes"
                                                confirmTitle:@"Save"
                                                       theme:self.currentTheme
                                                   onConfirm:^(NSInteger value) {
        NSInteger d = MAX(1, MIN(240, value));
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setInteger:d forKey:kK93DailyGoalDefaultsKey];
        [ud synchronize];
        [weakSelf reloadHomeData];
    }];
}

- (void)presentGoalSettingsPrompt {
    __weak typeof(self) weakSelf = self;
    NSArray<K93MenuAction *> *actions = @[
        [K93MenuAction actionWithTitle:@"Daily Reading Goal"
                              subtitle:nil
                            detailText:[NSString stringWithFormat:@"%ld min/day", (long)self.dailyGoalMinutes]
                              iconName:@"clock"
                                 style:K93MenuActionStyleDefault
                               checked:NO
                               handler:^{
            [weakSelf presentDailyGoalPicker];
        }],
        [K93MenuAction actionWithTitle:@"Books Read This Year"
                              subtitle:nil
                            detailText:[NSString stringWithFormat:@"%ld %@", (long)self.yearlyBooksGoal, (self.yearlyBooksGoal == 1 ? @"book" : @"books")]
                              iconName:@"book"
                                 style:K93MenuActionStyleDefault
                               checked:NO
                               handler:^{
            [weakSelf presentYearlyBookGoalPicker];
        }],
        [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]
    ];

    [K93ThemedMenuController presentMenuFrom:(self.parentViewController ?: self)
                                       title:@"Reading Goals"
                                     message:@"Adjust your daily minutes or yearly books target."
                                     actions:actions
                                  sourceView:nil
                                  sourceRect:CGRectZero
                                       theme:self.currentTheme];
}

- (void)handleContinueCardTap:(K93HomeContinueCard *)sender {
    if (sender.book && self.onOpenBook) {
        self.onOpenBook(sender.book);
    }
}

- (void)handleContinueCardLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    K93HomeContinueCard *card = (K93HomeContinueCard *)gr.view;
    if ([card isKindOfClass:[K93HomeContinueCard class]] && card.book && self.onShowBookMenu) {
        self.onShowBookMenu(card.book, card.bounds, card);
    }
}

- (void)handleFinishedSlotTap:(UIControl *)sender {
    NSInteger idx = sender.tag;
    if (idx >= 0 && (NSUInteger)idx < self.finishedBooks.count && self.onOpenBook) {
        self.onOpenBook(self.finishedBooks[(NSUInteger)idx]);
    }
}

- (void)handleRecentCardTap:(K93HomeRecentCard *)sender {
    if (sender.book && self.onOpenBook) {
        self.onOpenBook(sender.book);
    }
}

- (void)handleRecentCardLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    K93HomeRecentCard *card = (K93HomeRecentCard *)gr.view;
    if ([card isKindOfClass:[K93HomeRecentCard class]] && card.book && self.onShowBookMenu) {
        self.onShowBookMenu(card.book, card.bounds, card);
    }
}

@end
