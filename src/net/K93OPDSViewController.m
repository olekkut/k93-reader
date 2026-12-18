#import "K93OPDSViewController.h"
#import "K93OPDSClient.h"
#import "../core/K93MemoryCoordinator.h"
#import "../engines/K93Database.h"
#import "../engines/K93LibraryManager.h"
#import "../ui/K93Theme.h"
#import "../ui/K93BookCoverGenerator.h"
#import "../ui/K93GlassAssetFactory.h"
#import "../ui/K93ModalDismissHelper.h"
#import "../ui/K93OverlayViewController.h"
#import "../ui/K93RootShellViewController.h"
#import "../ui/K93LibraryViewController.h"

#import <ImageIO/ImageIO.h>
#import <math.h>

static const NSUInteger kK93DiscoverCoverCacheMaxBytes = 2U * 1024U * 1024U; /* Strict 2 MB NSCache cap */
static const NSUInteger kK93DiscoverCoverCacheMaxItems = 48U;

#pragma mark - Helpers

static BOOL k93_discover_isValidFeedURL(NSString *urlString) {
    if (urlString.length < 10) return NO;
    NSString *lower = urlString.lowercaseString;
    if (![lower hasPrefix:@"http://"] && ![lower hasPrefix:@"https://"]) {
        return NO;
    }
    NSURL *parsed = [NSURL URLWithString:urlString];
    return (parsed != nil && parsed.host.length > 0);
}

static UIColor *k93_discover_colorFromRGB(uint32_t rgb) {
    CGFloat r = (CGFloat)((rgb >> 16) & 0xFFU) / 255.0f;
    CGFloat g = (CGFloat)((rgb >> 8) & 0xFFU) / 255.0f;
    CGFloat b = (CGFloat)(rgb & 0xFFU) / 255.0f;
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0f];
}

static K93BookFormat k93_discover_bookFormatFromBadge(NSString *badge) {
    NSString *u = badge.uppercaseString ?: @"";
    if ([u isEqualToString:@"EPUB"]) return K93BookFormatEPUB;
    if ([u isEqualToString:@"PDF"])  return K93BookFormatPDF;
    if ([u isEqualToString:@"DJVU"] || [u isEqualToString:@"DJV"]) return K93BookFormatDjVu;
    if ([u isEqualToString:@"FB2"])  return K93BookFormatFB2;
    if ([u isEqualToString:@"MOBI"] || [u isEqualToString:@"AZW"] || [u isEqualToString:@"PRC"]) return K93BookFormatMOBI;
    if ([u isEqualToString:@"CBZ"])  return K93BookFormatCBZ;
    if ([u isEqualToString:@"MP3"] || [u isEqualToString:@"ZIP"]) return K93BookFormatMP3;
    if ([u isEqualToString:@"M4B"])  return K93BookFormatM4B;
    if ([u isEqualToString:@"RTF"])  return K93BookFormatRTF;
    if ([u isEqualToString:@"DOCX"]) return K93BookFormatDOCX;
    if ([u isEqualToString:@"HTML"] || [u isEqualToString:@"HTM"]) return K93BookFormatHTML;
    if ([u isEqualToString:@"MD"])   return K93BookFormatMD;
    if ([u isEqualToString:@"TXT"])  return K93BookFormatTXT;
    return K93BookFormatEPUB;
}

static UIColor *k93_discover_badgeColorForFormat(NSString *badge) {
    NSString *u = badge.uppercaseString ?: @"";
    if ([u isEqualToString:@"AUDIO"] || [u isEqualToString:@"MP3"] || [u isEqualToString:@"M4B"] || [u isEqualToString:@"ZIP"]) {
        return [UIColor colorWithRed:0.66f green:0.34f blue:0.16f alpha:1.0f];
    }
    if ([u isEqualToString:@"OPDS"] || [u isEqualToString:@"OPDS 1.2"] || [u isEqualToString:@"OPDS 2.0"]) {
        return [UIColor colorWithRed:0.18f green:0.44f blue:0.68f alpha:1.0f];
    }
    return [K93BookCoverGenerator badgeColorForFormat:k93_discover_bookFormatFromBadge(u)];
}

static NSString *k93_discover_formatBytes(int64_t bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%lld B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", (double)bytes / 1024.0];
    return [NSString stringWithFormat:@"%.2f MB", (double)bytes / (1024.0 * 1024.0)];
}

static UIImage *k93_discover_fallbackCoverForEntry(K93OPDSEntry *entry, CGSize size) {
    K93Book *synth = [[K93Book alloc] init];
    synth.title = entry.title.length > 0 ? entry.title : @"Untitled";
    synth.author = entry.author ?: @"";
    NSString *badge = entry.formatBadge.length > 0
        ? entry.formatBadge
        : ([entry primaryAcquisitionLink].suggestedExtension.uppercaseString ?: @"EPUB");
    synth.format = entry.isNavigation ? K93BookFormatTXT : k93_discover_bookFormatFromBadge(badge);
    return [[K93BookCoverGenerator sharedGenerator] coverImageForBook:synth size:size];
}

/* iOS 8-safe ImageIO thumbnail downsampler (zero full-bitmap decode spikes). */
static UIImage * _Nullable k93_discover_downsampleImageData(NSData *data, CGFloat maxPixelDimension, NSUInteger *outByteCost) {
    if (outByteCost) *outByteCost = 0;
    if (data.length < 16) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return nil;

    NSInteger maxPx = MAX(72, (NSInteger)lrint(maxPixelDimension));
    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(maxPx),
        (id)kCGImageSourceShouldCacheImmediately: @YES
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (!cgImg) return nil;

    NSUInteger bytes = (NSUInteger)(CGImageGetBytesPerRow(cgImg) * CGImageGetHeight(cgImg));
    UIImage *img = [UIImage imageWithCGImage:cgImg scale:1.0f orientation:UIImageOrientationUp];
    CGImageRelease(cgImg);
    if (outByteCost) *outByteCost = bytes;
    return img;
}

#pragma mark - Bounded 2 MB Remote Cover Thumbnail Cache

@interface K93DiscoverCoverCache : NSObject
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *imageCache;
@property (nonatomic, strong) NSMutableSet<NSString *> *inFlightURLs;
@property (nonatomic, strong) NSMutableSet<NSString *> *failedURLs;
@property (nonatomic, strong) dispatch_queue_t decodeQueue;
- (nullable UIImage *)cachedImageForURL:(NSString *)urlString;
- (void)fetchCoverURL:(NSString *)urlString
             maxPixel:(CGFloat)maxPixel
             username:(nullable NSString *)username
             password:(nullable NSString *)password
           completion:(void (^)(UIImage * _Nullable image))completion;
- (void)clearCache;
@end

@implementation K93DiscoverCoverCache

- (instancetype)init {
    self = [super init];
    if (self) {
        _imageCache = [[NSCache alloc] init];
        _imageCache.totalCostLimit = kK93DiscoverCoverCacheMaxBytes;
        _imageCache.countLimit = kK93DiscoverCoverCacheMaxItems;
        _inFlightURLs = [NSMutableSet set];
        _failedURLs = [NSMutableSet set];
        _decodeQueue = dispatch_queue_create("org.olekkut.k93reader.discover.coverdecode", DISPATCH_QUEUE_SERIAL);

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(clearCache) name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
        [nc addObserver:self selector:@selector(clearCache) name:K93MemoryCoordinatorDidTriggerTierNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)clearCache {
    [self.imageCache removeAllObjects];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.failedURLs removeAllObjects];
    });
}

- (nullable UIImage *)cachedImageForURL:(NSString *)urlString {
    if (urlString.length == 0) return nil;
    return [self.imageCache objectForKey:urlString];
}

- (void)fetchCoverURL:(NSString *)urlString
             maxPixel:(CGFloat)maxPixel
             username:(nullable NSString *)username
             password:(nullable NSString *)password
           completion:(void (^)(UIImage * _Nullable image))completion {
    if (urlString.length == 0) {
        if (completion) completion(nil);
        return;
    }
    /* Skip SVG vector covers (iOS 8 ImageIO cannot rasterize SVG; caller uses typographic cover). */
    NSString *lower = urlString.lowercaseString;
    if ([lower hasSuffix:@".svg"] || [lower rangeOfString:@".svg?"].location != NSNotFound) {
        if (completion) completion(nil);
        return;
    }

    UIImage *cached = [self.imageCache objectForKey:urlString];
    if (cached) {
        if (completion) completion(cached);
        return;
    }
    if ([self.failedURLs containsObject:urlString] || [self.inFlightURLs containsObject:urlString]) {
        return;
    }
    [self.inFlightURLs addObject:urlString];

    NSDictionary<NSString *, NSString *> *headers = @{
        @"User-Agent": K93OPDSUserAgentString,
        @"Accept": @"image/jpeg, image/png, image/*;q=0.8"
    };
    __weak typeof(self) weakSelf = self;
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:urlString
                                            headers:headers
                                               body:nil
                                           username:username
                                           password:password
                                         completion:^(K93HTTPResponse *response) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (response.error || response.statusCode < 200 || response.statusCode >= 300 || response.body.length < 16) {
            [s.inFlightURLs removeObject:urlString];
            if (s.failedURLs.count < 256) [s.failedURLs addObject:urlString];
            if (completion) completion(nil);
            return;
        }
        NSData *body = response.body;
        dispatch_async(s.decodeQueue, ^{
            NSUInteger cost = 0;
            UIImage *thumb = k93_discover_downsampleImageData(body, maxPixel, &cost);
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s2 = weakSelf;
                if (!s2) return;
                [s2.inFlightURLs removeObject:urlString];
                if (thumb) {
                    NSUInteger finalCost = (cost > 0) ? cost : (NSUInteger)(thumb.size.width * thumb.size.height * 4.0f);
                    [s2.imageCache setObject:thumb forKey:urlString cost:finalCost];
                } else if (s2.failedURLs.count < 256) {
                    [s2.failedURLs addObject:urlString];
                }
                if (completion) completion(thumb);
            });
        });
    }];
}

@end

#pragma mark - Feed History Entry (In-Tab Breadcrumb Navigation)

@interface K93DiscoverHistoryNode : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *urlString;
@property (nonatomic, assign) K93DiscoverSourceFormat formatHint;
@property (nonatomic, copy, nullable) NSString *searchTemplateURL;
@property (nonatomic, strong, nullable) K93OPDSFeed *feed;
@property (nonatomic, copy, nullable) NSString *activeSearchQuery;
@end

@implementation K93DiscoverHistoryNode
@end

#pragma mark - Source Shelf Card Cell (Horizontal Shelf)

@interface K93DiscoverSourceCardCell : UICollectionViewCell
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIView *accentStripe;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
- (void)configureWithCatalog:(K93OPDSCatalog *)catalog selected:(BOOL)selected theme:(K93Theme *)theme;
@end

@implementation K93DiscoverSourceCardCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;

        _cardView = [[UIView alloc] initWithFrame:CGRectZero];
        _cardView.opaque = YES;
        _cardView.clipsToBounds = YES;
        _cardView.layer.cornerRadius = 10.0f;
        _cardView.layer.borderWidth = 1.0f;
        [self.contentView addSubview:_cardView];

        _accentStripe = [[UIView alloc] initWithFrame:CGRectZero];
        _accentStripe.opaque = YES;
        [_cardView addSubview:_accentStripe];

        _badgeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _badgeLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:9.5f] ?: [UIFont boldSystemFontOfSize:9.5f];
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.textColor = [UIColor whiteColor];
        _badgeLabel.clipsToBounds = YES;
        _badgeLabel.layer.cornerRadius = 4.0f;
        [_cardView addSubview:_badgeLabel];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:13.5f] ?: [UIFont boldSystemFontOfSize:13.5f];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_cardView addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:11.0f] ?: [UIFont systemFontOfSize:11.0f];
        _subtitleLabel.numberOfLines = 2;
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_cardView addSubview:_subtitleLabel];
    }
    return self;
}

- (void)configureWithCatalog:(K93OPDSCatalog *)catalog selected:(BOOL)selected theme:(K93Theme *)theme {
    self.contentView.backgroundColor = theme.libraryBackgroundColor;
    self.cardView.backgroundColor = theme.libraryCardColor;
    self.cardView.layer.borderWidth = selected ? 2.0f : 1.0f;
    self.cardView.layer.borderColor = (selected ? theme.accentColor : theme.hairlineColor).CGColor;

    UIColor *accent = k93_discover_colorFromRGB(catalog.accentColorRGB);
    self.accentStripe.backgroundColor = accent;
    self.badgeLabel.backgroundColor = accent;
    self.badgeLabel.text = catalog.badgeText.length > 0 ? catalog.badgeText : @"OPDS";

    self.titleLabel.text = catalog.name.length > 0 ? catalog.name : @"Catalog";
    self.titleLabel.textColor = theme.textColor;

    self.subtitleLabel.text = catalog.subtitle.length > 0 ? catalog.subtitle : catalog.urlString;
    self.subtitleLabel.textColor = theme.secondaryTextColor;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.contentView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.contentView.bounds));
    self.cardView.frame = CGRectMake(0.0f, 0.0f, w, h);
    self.accentStripe.frame = CGRectMake(0.0f, 0.0f, 5.0f, h);

    CGFloat badgeW = 56.0f;
    CGFloat badgeH = 16.0f;
    CGFloat leftX = 13.0f;
    self.badgeLabel.frame = CGRectMake(w - badgeW - 8.0f, 9.0f, badgeW, badgeH);
    self.titleLabel.frame = CGRectMake(leftX, 8.0f, MAX(60.0f, w - leftX - badgeW - 14.0f), 19.0f);
    self.subtitleLabel.frame = CGRectMake(leftX, 31.0f, MAX(80.0f, w - leftX - 10.0f), h - 38.0f);
}

@end

#pragma mark - Book Cover Grid Cell (60-FPS Flat UICollectionViewCell)

@interface K93DiscoverBookGridCell : UICollectionViewCell
@property (nonatomic, strong) UIView *coverBorderView;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) UILabel *formatPillLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, copy, nullable) NSString *representedCoverURL;
- (void)configureWithEntry:(K93OPDSEntry *)entry coverImage:(UIImage *)coverImage theme:(K93Theme *)theme;
- (void)configureLoadMoreWithTheme:(K93Theme *)theme;
@end

@implementation K93DiscoverBookGridCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = YES;

        _coverBorderView = [[UIView alloc] initWithFrame:CGRectZero];
        _coverBorderView.opaque = YES;
        _coverBorderView.clipsToBounds = YES;
        _coverBorderView.layer.cornerRadius = 6.0f;
        _coverBorderView.layer.borderWidth = 1.0f;
        [self.contentView addSubview:_coverBorderView];

        _coverImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _coverImageView.contentMode = UIViewContentModeScaleAspectFill;
        _coverImageView.clipsToBounds = YES;
        _coverImageView.opaque = YES;
        [_coverBorderView addSubview:_coverImageView];

        _formatPillLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPillLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:9.5f] ?: [UIFont boldSystemFontOfSize:9.5f];
        _formatPillLabel.textColor = [UIColor whiteColor];
        _formatPillLabel.textAlignment = NSTextAlignmentCenter;
        _formatPillLabel.clipsToBounds = YES;
        _formatPillLabel.layer.cornerRadius = 4.0f;
        [_coverBorderView addSubview:_formatPillLabel];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0f] ?: [UIFont boldSystemFontOfSize:13.0f];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_titleLabel];

        _authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _authorLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:11.5f] ?: [UIFont systemFontOfSize:11.5f];
        _authorLabel.numberOfLines = 1;
        _authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_authorLabel];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.representedCoverURL = nil;
    self.coverImageView.image = nil;
    self.formatPillLabel.hidden = NO;
}

- (void)configureWithEntry:(K93OPDSEntry *)entry coverImage:(UIImage *)coverImage theme:(K93Theme *)theme {
    self.contentView.backgroundColor = theme.libraryBackgroundColor;
    self.coverBorderView.backgroundColor = theme.libraryCardColor;
    self.coverBorderView.layer.borderColor = theme.hairlineColor.CGColor;
    self.coverImageView.image = coverImage;

    if (entry.isNavigation) {
        self.formatPillLabel.text = @"SECTION";
        self.formatPillLabel.backgroundColor = [UIColor colorWithWhite:0.15f alpha:0.86f];
        self.formatPillLabel.hidden = NO;
    } else {
        NSString *fmt = entry.formatBadge.length > 0
            ? entry.formatBadge.uppercaseString
            : ([entry primaryAcquisitionLink].suggestedExtension.uppercaseString ?: @"EPUB");
        self.formatPillLabel.text = fmt;
        self.formatPillLabel.backgroundColor = k93_discover_badgeColorForFormat(fmt);
        self.formatPillLabel.hidden = (fmt.length == 0);
    }

    self.titleLabel.text = entry.title.length > 0 ? entry.title : @"Untitled";
    self.titleLabel.textColor = theme.textColor;

    NSString *sub = entry.author;
    if (sub.length == 0 && entry.duration.length > 0) {
        sub = entry.duration;
    } else if (sub.length == 0 && entry.isNavigation) {
        sub = entry.summary.length > 0 ? entry.summary : @"Browse section";
    }
    self.authorLabel.text = sub ?: @"";
    self.authorLabel.textColor = theme.secondaryTextColor;
    [self setNeedsLayout];
}

- (void)configureLoadMoreWithTheme:(K93Theme *)theme {
    self.representedCoverURL = nil;
    self.contentView.backgroundColor = theme.libraryBackgroundColor;
    self.coverBorderView.backgroundColor = theme.libraryCardColor;
    self.coverBorderView.layer.borderColor = theme.accentColor.CGColor;
    self.coverImageView.image = nil;
    self.formatPillLabel.hidden = NO;
    self.formatPillLabel.text = @"NEXT";
    self.formatPillLabel.backgroundColor = theme.accentColor;
    self.titleLabel.text = @"Load Next Page";
    self.titleLabel.textColor = theme.accentColor;
    self.authorLabel.text = @"More titles available";
    self.authorLabel.textColor = theme.secondaryTextColor;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.contentView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.contentView.bounds));
    if (w < 40.0f || h < 60.0f) return;

    CGFloat coverH = floorf((float)(w * 1.46f));
    CGFloat maxCoverH = h - 54.0f;
    if (coverH > maxCoverH) coverH = maxCoverH;

    self.coverBorderView.frame = CGRectMake(0.0f, 0.0f, w, coverH);
    self.coverImageView.frame = self.coverBorderView.bounds;

    CGFloat pillW = MIN(56.0f, w - 12.0f);
    CGFloat pillH = 18.0f;
    self.formatPillLabel.frame = CGRectMake(w - pillW - 6.0f, coverH - pillH - 6.0f, pillW, pillH);

    CGFloat titleY = coverH + 6.0f;
    self.titleLabel.frame = CGRectMake(0.0f, titleY, w, 32.0f);
    self.authorLabel.frame = CGRectMake(0.0f, titleY + 33.0f, w, 15.0f);
}

@end

#pragma mark - List View Row Cell

@interface K93DiscoverListCell : UITableViewCell
@property (nonatomic, strong) UIImageView *thumbImageView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *formatPill;
@property (nonatomic, assign) BOOL showsFormatPill;
@property (nonatomic, copy, nullable) NSString *representedCoverURL;
@end

@implementation K93DiscoverListCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _thumbImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _thumbImageView.contentMode = UIViewContentModeScaleAspectFill;
        _thumbImageView.clipsToBounds = YES;
        _thumbImageView.layer.cornerRadius = 4.0f;
        _thumbImageView.layer.borderWidth = 1.0f;
        [self.contentView addSubview:_thumbImageView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont boldSystemFontOfSize:15.0f];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:12.5f] ?: [UIFont systemFontOfSize:12.5f];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_subtitleLabel];

        _formatPill = [[UILabel alloc] initWithFrame:CGRectZero];
        _formatPill.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:10.5f] ?: [UIFont boldSystemFontOfSize:10.5f];
        _formatPill.textColor = [UIColor whiteColor];
        _formatPill.textAlignment = NSTextAlignmentCenter;
        _formatPill.clipsToBounds = YES;
        _formatPill.layer.cornerRadius = 4.0f;
        [self.contentView addSubview:_formatPill];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.representedCoverURL = nil;
    self.thumbImageView.image = nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.contentView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.contentView.bounds));

    CGFloat thumbW = 36.0f;
    CGFloat thumbH = 52.0f;
    self.thumbImageView.frame = CGRectMake(16.0f, floorf((float)((h - thumbH) * 0.5f)), thumbW, thumbH);

    CGFloat leftX = 16.0f + thumbW + 12.0f;
    CGFloat rightEdge = w - 14.0f;
    if (self.showsFormatPill) {
        self.formatPill.hidden = NO;
        CGFloat pillW = 54.0f;
        self.formatPill.frame = CGRectMake(rightEdge - pillW, floorf((float)((h - 22.0f) * 0.5f)), pillW, 22.0f);
        rightEdge -= (pillW + 10.0f);
    } else {
        self.formatPill.hidden = YES;
    }

    CGFloat textW = MAX(80.0f, rightEdge - leftX);
    self.titleLabel.frame = CGRectMake(leftX, 14.0f, textW, 20.0f);
    self.subtitleLabel.frame = CGRectMake(leftX, 38.0f, textW, 17.0f);
}

@end

#pragma mark - Book Store Detail Sheet (Themed Specular Glass Overlay, Sharp Unblurred Background!)

@interface K93DiscoverBookDetailSheet : K93OverlayViewController
@property (nonatomic, strong) K93OPDSEntry *entry;
@property (nonatomic, strong, nullable) UIImage *coverImage;
@property (nonatomic, copy, nullable) NSString *authUsername;
@property (nonatomic, copy, nullable) NSString *authPassword;
@property (nonatomic, copy, nullable) void (^onOpenSavedBook)(K93Book *book);

@property (nonatomic, strong) NSArray<K93OPDSLink *> *availableLinks;
@property (nonatomic, assign) NSUInteger selectedLinkIndex;
@property (nonatomic, assign) BOOL isDownloading;
@property (nonatomic, strong, nullable) K93Book *savedBook;

@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIScrollView *formatStrip;
@property (nonatomic, copy) NSArray<UIButton *> *formatButtons;
@property (nonatomic, strong) UITextView *descriptionView;
@property (nonatomic, strong) UIView *dividerView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *closeButton;
@end

@implementation K93DiscoverBookDetailSheet

- (instancetype)initWithEntry:(K93OPDSEntry *)entry
                   coverImage:(nullable UIImage *)coverImage
                     username:(nullable NSString *)username
                     password:(nullable NSString *)password
                        theme:(K93Theme *)theme {
    self = [super initWithTheme:theme];
    if (self) {
        _entry = entry;
        _coverImage = coverImage;
        _authUsername = [username copy];
        _authPassword = [password copy];
        _availableLinks = [entry acquisitionLinks];
        _selectedLinkIndex = 0;
        K93OPDSLink *primary = [entry primaryAcquisitionLink];
        if (primary) {
            NSUInteger idx = [_availableLinks indexOfObject:primary];
            if (idx != NSNotFound) _selectedLinkIndex = idx;
        }
        self.usesFrostedBackdrop = YES;
        self.dismissesOnBackgroundTap = YES;
    }
    return self;
}

- (BOOL)usesPopoverGlassStyle {
    return NO;
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    CGFloat w = floorf((float)MIN(540.0f, bounds.size.width - 40.0f));
    CGFloat h = floorf((float)MIN(500.0f, bounds.size.height - keyboardOverlap - 64.0f));
    CGFloat x = floorf((float)((bounds.size.width - w) * 0.5f));
    CGFloat y = floorf((float)MAX(32.0f, (bounds.size.height - keyboardOverlap - h) * 0.5f));
    return CGRectMake(x, y, w, h);
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.coverView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.coverView.contentMode = UIViewContentModeScaleAspectFill;
    self.coverView.clipsToBounds = YES;
    self.coverView.layer.cornerRadius = 8.0f;
    self.coverView.layer.borderWidth = 1.0f;
    self.coverView.image = self.coverImage ?: k93_discover_fallbackCoverForEntry(self.entry, CGSizeMake(140.0f, 210.0f));
    [self.cardContainerView addSubview:self.coverView];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont fontWithName:@"Georgia-Bold" size:20.0f] ?: [UIFont boldSystemFontOfSize:20.0f];
    self.titleLabel.numberOfLines = 3;
    self.titleLabel.text = self.entry.title.length > 0 ? self.entry.title : @"Untitled";
    [self.cardContainerView addSubview:self.titleLabel];

    self.authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.authorLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    self.authorLabel.numberOfLines = 2;
    self.authorLabel.text = self.entry.author.length > 0 ? self.entry.author : @"Public Domain / Open Catalog";
    [self.cardContainerView addSubview:self.authorLabel];

    self.metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.metaLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:12.0f] ?: [UIFont systemFontOfSize:12.0f];
    NSMutableArray<NSString *> *metaParts = [NSMutableArray array];
    if (self.entry.language.length > 0) {
        [metaParts addObject:[NSString stringWithFormat:@"Language: %@", self.entry.language.uppercaseString]];
    }
    if (self.entry.duration.length > 0) {
        [metaParts addObject:[NSString stringWithFormat:@"Duration: %@", self.entry.duration]];
    }
    self.metaLabel.text = [metaParts componentsJoinedByString:@"  |  "];
    [self.cardContainerView addSubview:self.metaLabel];

    self.formatStrip = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.formatStrip.showsHorizontalScrollIndicator = NO;
    [self.cardContainerView addSubview:self.formatStrip];

    NSMutableArray<UIButton *> *fBtns = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.availableLinks.count; i++) {
        K93OPDSLink *lk = self.availableLinks[i];
        NSString *lbl = (lk.formatBadge.length > 0 ? lk.formatBadge : lk.suggestedExtension).uppercaseString;
        if (lbl.length == 0) lbl = @"BOOK";
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = (NSInteger)i;
        b.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:11.5f] ?: [UIFont boldSystemFontOfSize:11.5f];
        [b setTitle:lbl forState:UIControlStateNormal];
        b.layer.cornerRadius = 6.0f;
        b.layer.borderWidth = 1.0f;
        [b addTarget:self action:@selector(handleFormatPillTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.formatStrip addSubview:b];
        [fBtns addObject:b];
    }
    self.formatButtons = fBtns;

    self.dividerView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardContainerView addSubview:self.dividerView];

    self.descriptionView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.descriptionView.editable = NO;
    self.descriptionView.selectable = NO;
    self.descriptionView.backgroundColor = [UIColor clearColor];
    self.descriptionView.font = [UIFont fontWithName:@"HelveticaNeue" size:13.5f] ?: [UIFont systemFontOfSize:13.5f];
    self.descriptionView.textContainerInset = UIEdgeInsetsMake(4.0f, 0.0f, 4.0f, 0.0f);
    self.descriptionView.text = self.entry.summary.length > 0
        ? self.entry.summary
        : @"Tap Download to Library to fetch and validate this book directly into your K93Reader library.";
    [self.cardContainerView addSubview:self.descriptionView];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:12.5f] ?: [UIFont systemFontOfSize:12.5f];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.numberOfLines = 2;
    self.statusLabel.hidden = YES;
    [self.cardContainerView addSubview:self.statusLabel];

    self.progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressView.hidden = YES;
    [self.cardContainerView addSubview:self.progressView];

    self.primaryButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.primaryButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:15.0f] ?: [UIFont boldSystemFontOfSize:15.0f];
    self.primaryButton.layer.cornerRadius = 10.0f;
    [self.primaryButton setTitle:@"Download to Library" forState:UIControlStateNormal];
    [self.primaryButton addTarget:self action:@selector(handlePrimaryButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.cardContainerView addSubview:self.primaryButton];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.closeButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.5f] ?: [UIFont systemFontOfSize:14.5f];
    self.closeButton.layer.cornerRadius = 10.0f;
    self.closeButton.layer.borderWidth = 1.0f;
    [self.closeButton setTitle:@"Close" forState:UIControlStateNormal];
    [self.closeButton addTarget:self action:@selector(handleCloseTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.cardContainerView addSubview:self.closeButton];

    [self applyTheme:self.theme];
}

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    if (!self.isViewLoaded) return;

    self.coverView.layer.borderColor = theme.hairlineColor.CGColor;
    self.titleLabel.textColor = theme.primaryOnGlassColor;
    self.authorLabel.textColor = theme.accentOnGlassColor;
    self.metaLabel.textColor = theme.secondaryOnGlassColor;
    self.dividerView.backgroundColor = theme.outerBorderColor;
    self.descriptionView.textColor = theme.primaryOnGlassColor;
    self.statusLabel.textColor = theme.secondaryOnGlassColor;
    self.progressView.progressTintColor = theme.accentOnGlassColor;
    self.progressView.trackTintColor = theme.progressTrackColor;

    [self updateFormatButtonStyles];
    [self updatePrimaryButtonStyle];

    self.closeButton.backgroundColor = [UIColor clearColor];
    self.closeButton.layer.borderColor = theme.outerBorderColor.CGColor;
    [self.closeButton setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
}

- (void)updateFormatButtonStyles {
    for (NSUInteger i = 0; i < self.formatButtons.count; i++) {
        UIButton *b = self.formatButtons[i];
        BOOL sel = (i == self.selectedLinkIndex);
        NSString *lbl = [b titleForState:UIControlStateNormal] ?: @"EPUB";
        UIColor *fmtCol = k93_discover_badgeColorForFormat(lbl);
        if (sel) {
            b.backgroundColor = fmtCol;
            b.layer.borderColor = fmtCol.CGColor;
            [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        } else {
            b.backgroundColor = [UIColor clearColor];
            b.layer.borderColor = self.theme.outerBorderColor.CGColor;
            [b setTitleColor:self.theme.primaryOnGlassColor forState:UIControlStateNormal];
        }
    }
}

- (void)updatePrimaryButtonStyle {
    if (self.savedBook) {
        self.primaryButton.backgroundColor = [UIColor colorWithRed:0.13f green:0.58f blue:0.38f alpha:1.0f];
        [self.primaryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [self.primaryButton setTitle:@"Open Book" forState:UIControlStateNormal];
        self.primaryButton.enabled = YES;
    } else if (self.isDownloading) {
        self.primaryButton.backgroundColor = [self.theme.accentOnGlassColor colorWithAlphaComponent:0.55f];
        [self.primaryButton setTitleColor:self.theme.onAccentButtonColor forState:UIControlStateNormal];
        [self.primaryButton setTitle:@"Downloading..." forState:UIControlStateNormal];
        self.primaryButton.enabled = NO;
    } else {
        self.primaryButton.backgroundColor = self.theme.accentOnGlassColor;
        [self.primaryButton setTitleColor:self.theme.onAccentButtonColor forState:UIControlStateNormal];
        NSString *fmtTitle = @"Download to Library";
        if (self.selectedLinkIndex < self.availableLinks.count) {
            K93OPDSLink *lk = self.availableLinks[self.selectedLinkIndex];
            NSString *ext = (lk.formatBadge.length > 0 ? lk.formatBadge : lk.suggestedExtension).uppercaseString;
            if (ext.length > 0) {
                fmtTitle = [NSString stringWithFormat:@"Download %@ to Library", ext];
            }
        }
        [self.primaryButton setTitle:fmtTitle forState:UIControlStateNormal];
        self.primaryButton.enabled = (self.availableLinks.count > 0);
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.cardContainerView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.cardContainerView.bounds));
    if (w < 100.0f || h < 100.0f) return;

    CGFloat pad = 20.0f;
    CGFloat coverW = 128.0f;
    CGFloat coverH = 192.0f;
    self.coverView.frame = CGRectMake(pad, pad, coverW, coverH);

    CGFloat infoX = pad + coverW + 16.0f;
    CGFloat infoW = MAX(100.0f, w - infoX - pad);

    CGSize titleSz = [self.titleLabel sizeThatFits:CGSizeMake(infoW, 74.0f)];
    CGFloat titleH = MIN(74.0f, ceilf((float)titleSz.height));
    self.titleLabel.frame = CGRectMake(infoX, pad, infoW, titleH);

    CGFloat authorY = pad + titleH + 6.0f;
    self.authorLabel.frame = CGRectMake(infoX, authorY, infoW, 34.0f);

    CGFloat metaY = authorY + 38.0f;
    self.metaLabel.frame = CGRectMake(infoX, metaY, infoW, 18.0f);

    CGFloat fmtY = metaY + (self.metaLabel.text.length > 0 ? 26.0f : 8.0f);
    self.formatStrip.frame = CGRectMake(infoX, fmtY, infoW, 32.0f);
    CGFloat fx = 0.0f;
    for (UIButton *b in self.formatButtons) {
        CGSize bsz = [b sizeThatFits:CGSizeMake(120.0f, 28.0f)];
        CGFloat bw = MAX(52.0f, ceilf((float)bsz.width) + 18.0f);
        b.frame = CGRectMake(fx, 2.0f, bw, 28.0f);
        fx += bw + 8.0f;
    }
    self.formatStrip.contentSize = CGSizeMake(fx, 32.0f);

    CGFloat divY = MAX(pad + coverH + 14.0f, fmtY + 42.0f);
    self.dividerView.frame = CGRectMake(pad, divY, w - pad * 2.0f, 1.0f);

    CGFloat btnH = 44.0f;
    CGFloat btnY = h - pad - btnH;
    CGFloat closeW = 96.0f;
    self.closeButton.frame = CGRectMake(pad, btnY, closeW, btnH);
    self.primaryButton.frame = CGRectMake(pad + closeW + 12.0f, btnY, MAX(120.0f, w - pad * 2.0f - closeW - 12.0f), btnH);

    CGFloat progY = btnY - 12.0f;
    self.progressView.frame = CGRectMake(pad, progY, w - pad * 2.0f, 4.0f);
    CGFloat statusY = progY - 34.0f;
    self.statusLabel.frame = CGRectMake(pad, statusY, w - pad * 2.0f, 30.0f);

    CGFloat descBottom = (self.statusLabel.hidden && self.progressView.hidden) ? (btnY - 12.0f) : (statusY - 6.0f);
    CGFloat descY = divY + 10.0f;
    self.descriptionView.frame = CGRectMake(pad, descY, w - pad * 2.0f, MAX(40.0f, descBottom - descY));
}

- (void)handleFormatPillTapped:(UIButton *)sender {
    if (self.isDownloading) return;
    NSUInteger idx = (NSUInteger)sender.tag;
    if (idx < self.availableLinks.count) {
        self.selectedLinkIndex = idx;
        [self updateFormatButtonStyles];
        [self updatePrimaryButtonStyle];
    }
}

- (void)handleCloseTapped {
    [self dismissOverlayWithCompletion:nil];
}

- (void)handlePrimaryButtonTapped {
    if (self.savedBook) {
        K93Book *bookToOpen = self.savedBook;
        void (^openBlock)(K93Book *) = self.onOpenSavedBook;
        [self dismissOverlayWithCompletion:^{
            if (openBlock) openBlock(bookToOpen);
        }];
        return;
    }
    if (self.isDownloading || self.selectedLinkIndex >= self.availableLinks.count) return;

    K93OPDSLink *selectedLink = self.availableLinks[self.selectedLinkIndex];
    self.isDownloading = YES;
    self.statusLabel.hidden = NO;
    self.statusLabel.textColor = self.theme.secondaryOnGlassColor;
    self.statusLabel.text = @"Connecting...";
    self.progressView.hidden = NO;
    self.progressView.progress = 0.05f;
    [self updatePrimaryButtonStyle];
    [self.view setNeedsLayout];

    NSString *destDir = [K93LibraryManager sharedManager].rootDirectory;
    [[K93LibraryManager sharedManager] ensureDirectoriesExist];

    __weak typeof(self) weakSelf = self;
    [[K93OPDSClient sharedClient] downloadEntry:self.entry
                                           link:selectedLink
                                       username:self.authUsername
                                       password:self.authPassword
                                  intoDirectory:destDir
                                       progress:^(int64_t bytesReceived, int64_t expectedBytes) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (expectedBytes > 0) {
            float frac = (float)((double)bytesReceived / (double)expectedBytes);
            s.progressView.progress = MIN(1.0f, MAX(0.0f, frac));
            s.statusLabel.text = [NSString stringWithFormat:@"Downloading %d%% (%@ / %@)",
                                  (int)(frac * 100.0f),
                                  k93_discover_formatBytes(bytesReceived),
                                  k93_discover_formatBytes(expectedBytes)];
        } else {
            s.progressView.progress = 0.45f;
            s.statusLabel.text = [NSString stringWithFormat:@"Downloading %@", k93_discover_formatBytes(bytesReceived)];
        }
    } completion:^(NSString * _Nullable savedPath, NSError * _Nullable error) {
        K93Book *indexed = nil;
        if (savedPath.length > 0 && !error) {
            indexed = [[K93LibraryManager sharedManager] refreshBookAtPath:savedPath];
            if (!indexed) {
                indexed = [[K93Database sharedDatabase] bookForPath:savedPath];
            }
        }
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.isDownloading = NO;
        if (savedPath.length > 0 && !error) {
            s.savedBook = indexed;
            s.progressView.progress = 1.0f;
            s.progressView.progressTintColor = [UIColor colorWithRed:0.13f green:0.58f blue:0.38f alpha:1.0f];
            s.statusLabel.textColor = [UIColor colorWithRed:0.13f green:0.58f blue:0.38f alpha:1.0f];
            s.statusLabel.text = [NSString stringWithFormat:@"Saved & verified: %@", savedPath.lastPathComponent];
        } else {
            s.progressView.hidden = YES;
            s.statusLabel.textColor = s.theme.destructiveOnGlassColor;
            s.statusLabel.text = error.localizedDescription ?: @"Download failed.";
        }
        [s updatePrimaryButtonStyle];
        [s.view setNeedsLayout];
    }];
}

@end

#pragma mark - K93OPDSViewController

@interface K93OPDSViewController () <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>

@property (nonatomic, assign) BOOL isRootCatalogList;
@property (nonatomic, copy, nullable) NSString *initialFeedURL;
@property (nonatomic, copy, nullable) NSString *initialTitle;
@property (nonatomic, copy, nullable) NSString *authUsername;
@property (nonatomic, copy, nullable) NSString *authPassword;

@property (nonatomic, assign, readwrite) K93DiscoverCategory activeCategory;
@property (nonatomic, assign, readwrite) BOOL isGridMode;
@property (nonatomic, assign) BOOL userExplicitlyPickedLayout;
@property (nonatomic, strong, readwrite, nullable) K93OPDSCatalog *activeCatalog;
@property (nonatomic, strong, readwrite, nullable) K93OPDSFeed *activeFeed;

@property (nonatomic, strong) NSArray<K93OPDSCatalog *> *visibleSources;
@property (nonatomic, strong) NSArray<K93OPDSCatalog *> *customCatalogs;
@property (nonatomic, strong) NSMutableArray<K93DiscoverHistoryNode *> *historyStack;
@property (nonatomic, strong) NSArray<K93OPDSEntry *> *filteredEntries;
@property (nonatomic, copy) NSString *localFilterQuery;
@property (nonatomic, copy) NSString *activeWikisourceLang;

@property (nonatomic, assign) BOOL isLoading;
@property (nonatomic, assign) BOOL didAutoLoadInitialSource;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic, assign) BOOL lastErrorWasAuthRequired;
@property (nonatomic, assign) NSUInteger activeFetchToken;

@property (nonatomic, strong) K93DiscoverCoverCache *coverCache;

/* Storefront Header Chrome */
@property (nonatomic, strong) UIScrollView *categoryScrollView;
@property (nonatomic, copy) NSArray<UIButton *> *categoryButtons;
@property (nonatomic, strong) UIButton *addFeedButton;
@property (nonatomic, strong) UICollectionView *sourceShelfView;
@property (nonatomic, strong) UIView *shelfDividerView;

/* Active Catalog Toolbar: Breadcrumb Back + Search Bar + View Toggle + Login */
@property (nonatomic, strong) UIView *catalogBarView;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UILabel *breadcrumbLabel;
@property (nonatomic, strong) UIView *searchContainerView;
@property (nonatomic, strong) UIImageView *searchIconView;
@property (nonatomic, strong, readwrite) UITextField *inlineSearchField;
@property (nonatomic, strong) UIButton *layoutToggleButton;
@property (nonatomic, strong) UIButton *authButton;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;

/* Optional Wikisource Multi-Language Switcher Bar */
@property (nonatomic, strong) UIScrollView *wikiLangScrollView;
@property (nonatomic, copy) NSArray<UIButton *> *wikiLangButtons;

/* Main Catalog Views */
@property (nonatomic, strong, readwrite) UICollectionView *coverGridCollectionView;
@property (nonatomic, strong, readwrite) UITableView *listTableView;

/* State Overlay (Loading / Empty / Error) */
@property (nonatomic, strong) UIView *stateContainer;
@property (nonatomic, strong) UILabel *stateTitleLabel;
@property (nonatomic, strong) UILabel *stateDetailLabel;
@property (nonatomic, strong) UIButton *stateActionButton;

@end

@implementation K93OPDSViewController

- (instancetype)initWithCatalogList {
    return [self initWithCatalogListForThemeMode:[K93Theme savedGlobalThemeMode]];
}

- (instancetype)initWithCatalogListForThemeMode:(K93ThemeMode)themeMode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _isRootCatalogList = YES;
        _themeMode = themeMode;
        _activeCategory = K93DiscoverCategoryAll;
        _isGridMode = YES;
        _activeWikisourceLang = @"en";
        _historyStack = [NSMutableArray array];
        _filteredEntries = @[];
        _localFilterQuery = @"";
        _coverCache = [[K93DiscoverCoverCache alloc] init];
        self.title = @"Discover";
        self.preferredContentSize = CGSizeMake(620.0f, 680.0f);
    }
    return self;
}

- (instancetype)initWithFeedURL:(NSString *)urlString title:(NSString *)title {
    return [self initWithFeedURL:urlString title:title username:nil password:nil themeMode:[K93Theme savedGlobalThemeMode]];
}

- (instancetype)initWithFeedURL:(NSString *)urlString
                          title:(NSString *)title
                      themeMode:(K93ThemeMode)themeMode {
    return [self initWithFeedURL:urlString title:title username:nil password:nil themeMode:themeMode];
}

- (instancetype)initWithFeedURL:(NSString *)urlString
                          title:(NSString *)title
                       username:(nullable NSString *)username
                       password:(nullable NSString *)password
                      themeMode:(K93ThemeMode)themeMode {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _isRootCatalogList = NO;
        _initialFeedURL = [urlString copy];
        _initialTitle = [title copy];
        _authUsername = [username copy];
        _authPassword = [password copy];
        _themeMode = themeMode;
        _activeCategory = K93DiscoverCategoryAll;
        _isGridMode = YES;
        _activeWikisourceLang = @"en";
        _historyStack = [NSMutableArray array];
        _filteredEntries = @[];
        _localFilterQuery = @"";
        _coverCache = [[K93DiscoverCoverCache alloc] init];
        self.title = title.length > 0 ? title : @"Discover";
        self.preferredContentSize = CGSizeMake(620.0f, 680.0f);
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)setBottomContentInset:(CGFloat)bottomContentInset {
    if (fabs(_bottomContentInset - bottomContentInset) < 0.5) return;
    _bottomContentInset = bottomContentInset;
    if (self.isViewLoaded) {
        [self updateScrollViewInsets];
    }
}

- (void)setThemeMode:(K93ThemeMode)themeMode {
    _themeMode = themeMode;
    if (self.isViewLoaded) {
        [self applyTheme];
    }
}

#pragma mark - View Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.automaticallyAdjustsScrollViewInsets = NO;

    [self buildStorefrontChrome];
    [self buildCatalogContentViews];
    [self buildStateOverlay];

    if (!self.embeddedInShell) {
        self.navigationItem.leftBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(dismissSelf)];
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithTitle:@"+ Add Feed"
                                             style:UIBarButtonItemStylePlain
                                            target:self
                                            action:@selector(promptAddCustomCatalog)];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleThemeNotification:)
                                                 name:K93ThemeDidChangeNotification
                                               object:nil];

    [self reloadSourcesForActiveCategory];
    [self applyTheme];

    if (!self.isRootCatalogList && self.initialFeedURL.length > 0) {
        K93OPDSCatalog *direct = [[K93OPDSCatalog alloc] init];
        direct.name = self.initialTitle.length > 0 ? self.initialTitle : @"Catalog";
        direct.urlString = self.initialFeedURL;
        direct.username = self.authUsername;
        direct.password = self.authPassword;
        direct.formatHint = K93_DISCOVER_FMT_AUTO;
        [self openCatalog:direct];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSourcesForActiveCategory];
    [self applyTheme];

    if (self.isRootCatalogList && !self.didAutoLoadInitialSource && !self.activeFeed && self.visibleSources.count > 0) {
        self.didAutoLoadInitialSource = YES;
        [self openCatalog:self.visibleSources.firstObject];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.embeddedInShell) {
        [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (!self.embeddedInShell) {
        [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
    }
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Build UI Hierarchy

- (void)buildStorefrontChrome {
    /* 1. Top Category Strip + "+ Add Feed" Button */
    self.categoryScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.categoryScrollView.showsHorizontalScrollIndicator = NO;
    self.categoryScrollView.alwaysBounceHorizontal = YES;
    [self.view addSubview:self.categoryScrollView];

    NSArray<NSNumber *> *cats = @[
        @(K93DiscoverCategoryAll),
        @(K93DiscoverCategoryPublicDomain),
        @(K93DiscoverCategoryAcademic),
        @(K93DiscoverCategoryMultilingual),
        @(K93DiscoverCategoryAudiobooks),
        @(K93DiscoverCategoryCustom)
    ];
    NSMutableArray<UIButton *> *cBtns = [NSMutableArray arrayWithCapacity:cats.count];
    for (NSNumber *cn in cats) {
        K93DiscoverCategory cat = (K93DiscoverCategory)cn.integerValue;
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = cat;
        b.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0f] ?: [UIFont systemFontOfSize:13.0f];
        [b setTitle:[K93OPDSClient displayTitleForCategory:cat] forState:UIControlStateNormal];
        b.layer.cornerRadius = 15.0f;
        b.layer.borderWidth = 1.0f;
        [b addTarget:self action:@selector(handleCategoryButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.categoryScrollView addSubview:b];
        [cBtns addObject:b];
    }
    self.categoryButtons = cBtns;

    self.addFeedButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.addFeedButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.0f] ?: [UIFont boldSystemFontOfSize:13.0f];
    [self.addFeedButton setTitle:@"+ Add Feed" forState:UIControlStateNormal];
    self.addFeedButton.layer.cornerRadius = 15.0f;
    self.addFeedButton.layer.borderWidth = 1.0f;
    [self.addFeedButton addTarget:self action:@selector(promptAddCustomCatalog) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.addFeedButton];

    /* 2. Horizontal Source Cards Shelf */
    UICollectionViewFlowLayout *shelfLayout = [[UICollectionViewFlowLayout alloc] init];
    shelfLayout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    shelfLayout.itemSize = CGSizeMake(204.0f, 76.0f);
    shelfLayout.minimumInteritemSpacing = 10.0f;
    shelfLayout.minimumLineSpacing = 10.0f;
    shelfLayout.sectionInset = UIEdgeInsetsMake(4.0f, 16.0f, 4.0f, 16.0f);

    self.sourceShelfView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:shelfLayout];
    self.sourceShelfView.dataSource = self;
    self.sourceShelfView.delegate = self;
    self.sourceShelfView.showsHorizontalScrollIndicator = NO;
    self.sourceShelfView.alwaysBounceHorizontal = YES;
    [self.sourceShelfView registerClass:[K93DiscoverSourceCardCell class] forCellWithReuseIdentifier:@"K93SourceCard"];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleSourceShelfLongPress:)];
    lp.minimumPressDuration = 0.45;
    [self.sourceShelfView addGestureRecognizer:lp];
    [self.view addSubview:self.sourceShelfView];

    self.shelfDividerView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.shelfDividerView];

    /* 3. Active Catalog Bar: Breadcrumb Back + Search Field + Grid/List Toggle + Auth */
    self.catalogBarView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.catalogBarView];

    self.backButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.backButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:13.5f] ?: [UIFont boldSystemFontOfSize:13.5f];
    [self.backButton setTitle:@"< Back" forState:UIControlStateNormal];
    self.backButton.layer.cornerRadius = 8.0f;
    self.backButton.layer.borderWidth = 1.0f;
    [self.backButton addTarget:self action:@selector(handleBreadcrumbBackTapped) forControlEvents:UIControlEventTouchUpInside];
    self.backButton.hidden = YES;
    [self.catalogBarView addSubview:self.backButton];

    self.breadcrumbLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.breadcrumbLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:15.0f] ?: [UIFont boldSystemFontOfSize:15.0f];
    self.breadcrumbLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.catalogBarView addSubview:self.breadcrumbLabel];

    self.searchContainerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.searchContainerView.layer.cornerRadius = 9.0f;
    self.searchContainerView.layer.borderWidth = 1.0f;
    [self.catalogBarView addSubview:self.searchContainerView];

    self.searchIconView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.searchIconView.contentMode = UIViewContentModeCenter;
    [self.searchContainerView addSubview:self.searchIconView];

    self.inlineSearchField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.inlineSearchField.font = [UIFont fontWithName:@"HelveticaNeue" size:13.5f] ?: [UIFont systemFontOfSize:13.5f];
    self.inlineSearchField.returnKeyType = UIReturnKeySearch;
    self.inlineSearchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.inlineSearchField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.inlineSearchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.inlineSearchField.delegate = self;
    [self.inlineSearchField addTarget:self action:@selector(handleSearchFieldChanged:) forControlEvents:UIControlEventEditingChanged];
    [self.searchContainerView addSubview:self.inlineSearchField];

    self.layoutToggleButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.layoutToggleButton.layer.cornerRadius = 8.0f;
    self.layoutToggleButton.layer.borderWidth = 1.0f;
    self.layoutToggleButton.accessibilityLabel = @"Toggle Grid or List View";
    [self.layoutToggleButton addTarget:self action:@selector(handleLayoutToggleTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.catalogBarView addSubview:self.layoutToggleButton];

    self.authButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.authButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:12.5f] ?: [UIFont systemFontOfSize:12.5f];
    [self.authButton setTitle:@"Login" forState:UIControlStateNormal];
    self.authButton.layer.cornerRadius = 8.0f;
    self.authButton.layer.borderWidth = 1.0f;
    [self.authButton addTarget:self action:@selector(promptFeedLogin) forControlEvents:UIControlEventTouchUpInside];
    self.authButton.hidden = YES;
    [self.catalogBarView addSubview:self.authButton];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    self.spinner.hidesWhenStopped = YES;
    [self.catalogBarView addSubview:self.spinner];

    /* 4. Optional Wikisource Multi-Language Switcher Bar */
    self.wikiLangScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.wikiLangScrollView.showsHorizontalScrollIndicator = NO;
    self.wikiLangScrollView.hidden = YES;
    [self.view addSubview:self.wikiLangScrollView];

    NSArray<NSString *> *langs = [K93OPDSClient supportedWikisourceLanguages];
    NSMutableArray<UIButton *> *wBtns = [NSMutableArray arrayWithCapacity:langs.count];
    for (NSUInteger i = 0; i < langs.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = (NSInteger)i;
        b.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:12.0f] ?: [UIFont boldSystemFontOfSize:12.0f];
        [b setTitle:[NSString stringWithFormat:@"Wikisource %@", langs[i].uppercaseString] forState:UIControlStateNormal];
        b.layer.cornerRadius = 12.0f;
        b.layer.borderWidth = 1.0f;
        [b addTarget:self action:@selector(handleWikisourceLangTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.wikiLangScrollView addSubview:b];
        [wBtns addObject:b];
    }
    self.wikiLangButtons = wBtns;
}

- (void)buildCatalogContentViews {
    UICollectionViewFlowLayout *gridLayout = [[UICollectionViewFlowLayout alloc] init];
    gridLayout.scrollDirection = UICollectionViewScrollDirectionVertical;
    gridLayout.minimumInteritemSpacing = 14.0f;
    gridLayout.minimumLineSpacing = 18.0f;
    gridLayout.sectionInset = UIEdgeInsetsMake(14.0f, 16.0f, 24.0f, 16.0f);

    self.coverGridCollectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:gridLayout];
    self.coverGridCollectionView.dataSource = self;
    self.coverGridCollectionView.delegate = self;
    self.coverGridCollectionView.alwaysBounceVertical = YES;
    self.coverGridCollectionView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.coverGridCollectionView registerClass:[K93DiscoverBookGridCell class] forCellWithReuseIdentifier:@"K93DiscoverBookGridCell"];
    [self.view addSubview:self.coverGridCollectionView];

    self.listTableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.listTableView.dataSource = self;
    self.listTableView.delegate = self;
    self.listTableView.rowHeight = 68.0f;
    self.listTableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    self.listTableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.listTableView registerClass:[K93DiscoverListCell class] forCellReuseIdentifier:@"K93DiscoverListCell"];
    self.listTableView.hidden = YES;
    [self.view addSubview:self.listTableView];
}

- (void)buildStateOverlay {
    self.stateContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.stateContainer.hidden = YES;
    [self.view addSubview:self.stateContainer];

    self.stateTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.stateTitleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:17.0f] ?: [UIFont boldSystemFontOfSize:17.0f];
    self.stateTitleLabel.textAlignment = NSTextAlignmentCenter;
    self.stateTitleLabel.numberOfLines = 2;
    [self.stateContainer addSubview:self.stateTitleLabel];

    self.stateDetailLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.stateDetailLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:13.5f] ?: [UIFont systemFontOfSize:13.5f];
    self.stateDetailLabel.textAlignment = NSTextAlignmentCenter;
    self.stateDetailLabel.numberOfLines = 4;
    [self.stateContainer addSubview:self.stateDetailLabel];

    self.stateActionButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.stateActionButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:14.0f] ?: [UIFont boldSystemFontOfSize:14.0f];
    self.stateActionButton.layer.cornerRadius = 9.0f;
    [self.stateActionButton addTarget:self action:@selector(stateActionTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.stateContainer addSubview:self.stateActionButton];
}

#pragma mark - Layout (Integer-Snapped for 768x1024 Portrait & 1024x768 Landscape)

- (void)updateScrollViewInsets {
    UIEdgeInsets bottom = UIEdgeInsetsMake(0.0f, 0.0f, 16.0f + self.bottomContentInset, 0.0f);
    self.coverGridCollectionView.contentInset = bottom;
    self.coverGridCollectionView.scrollIndicatorInsets = bottom;
    self.listTableView.contentInset = bottom;
    self.listTableView.scrollIndicatorInsets = bottom;
}

- (BOOL)isViewingWikisource {
    return (self.activeCatalog.formatHint == K93_DISCOVER_FMT_WIKISOURCE_JSON ||
            self.activeFeed.detectedFormat == K93_DISCOVER_FMT_WIKISOURCE_JSON);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.view.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.view.bounds));
    if (w < 200.0f || h < 200.0f) return;

    CGFloat topY = self.embeddedInShell ? 84.0f : 68.0f;
    CGFloat sidePad = 16.0f;

    /* Category Strip + Add Feed */
    CGFloat addW = 104.0f;
    CGFloat catH = 38.0f;
    self.addFeedButton.frame = CGRectMake(w - sidePad - addW, topY + 4.0f, addW, 30.0f);
    self.categoryScrollView.frame = CGRectMake(0.0f, topY, MAX(120.0f, w - sidePad - addW - 8.0f), catH);

    CGFloat cx = sidePad;
    for (UIButton *b in self.categoryButtons) {
        CGSize bsz = [b sizeThatFits:CGSizeMake(180.0f, 30.0f)];
        CGFloat bw = ceilf((float)bsz.width) + 22.0f;
        b.frame = CGRectMake(cx, 4.0f, bw, 30.0f);
        cx += bw + 8.0f;
    }
    self.categoryScrollView.contentSize = CGSizeMake(cx + 8.0f, catH);

    /* Horizontal Source Cards Shelf */
    CGFloat shelfY = topY + catH + 4.0f;
    CGFloat shelfH = self.isRootCatalogList ? 84.0f : 0.0f;
    self.sourceShelfView.hidden = !self.isRootCatalogList;
    self.sourceShelfView.frame = CGRectMake(0.0f, shelfY, w, shelfH);

    CGFloat divY = shelfY + shelfH + (shelfH > 0.0f ? 4.0f : 0.0f);
    self.shelfDividerView.frame = CGRectMake(0.0f, divY, w, 1.0f);

    /* Active Catalog Toolbar: Back + Title + Search + Toggle + Auth */
    CGFloat barY = divY + 1.0f;
    CGFloat barH = 48.0f;
    self.catalogBarView.frame = CGRectMake(0.0f, barY, w, barH);

    CGFloat leftX = sidePad;
    if (!self.backButton.hidden) {
        self.backButton.frame = CGRectMake(leftX, 8.0f, 68.0f, 32.0f);
        leftX += 76.0f;
    }

    CGFloat rightEdge = w - sidePad;
    self.layoutToggleButton.frame = CGRectMake(rightEdge - 36.0f, 8.0f, 36.0f, 32.0f);
    rightEdge -= 44.0f;

    if (!self.authButton.hidden) {
        self.authButton.frame = CGRectMake(rightEdge - 58.0f, 8.0f, 58.0f, 32.0f);
        rightEdge -= 66.0f;
    }

    if (self.isLoading) {
        self.spinner.frame = CGRectMake(rightEdge - 24.0f, 14.0f, 20.0f, 20.0f);
        rightEdge -= 30.0f;
    }

    CGFloat searchW = floorf((float)MIN(310.0f, MAX(180.0f, w * 0.34f)));
    CGFloat searchX = MAX(leftX + 120.0f, rightEdge - searchW);
    searchW = MAX(120.0f, rightEdge - searchX);
    self.searchContainerView.frame = CGRectMake(searchX, 8.0f, searchW, 32.0f);
    self.searchIconView.frame = CGRectMake(6.0f, 6.0f, 20.0f, 20.0f);
    self.inlineSearchField.frame = CGRectMake(28.0f, 1.0f, MAX(60.0f, searchW - 34.0f), 30.0f);

    self.breadcrumbLabel.frame = CGRectMake(leftX, 8.0f, MAX(60.0f, searchX - leftX - 12.0f), 32.0f);

    /* Optional Wikisource Language Switcher Bar */
    CGFloat contentY = barY + barH;
    BOOL showWiki = [self isViewingWikisource];
    self.wikiLangScrollView.hidden = !showWiki;
    if (showWiki) {
        CGFloat wikiH = 36.0f;
        self.wikiLangScrollView.frame = CGRectMake(0.0f, contentY, w, wikiH);
        CGFloat wx = sidePad;
        for (UIButton *b in self.wikiLangButtons) {
            CGSize wsz = [b sizeThatFits:CGSizeMake(140.0f, 24.0f)];
            CGFloat bw = ceilf((float)wsz.width) + 20.0f;
            b.frame = CGRectMake(wx, 6.0f, bw, 24.0f);
            wx += bw + 8.0f;
        }
        self.wikiLangScrollView.contentSize = CGSizeMake(wx + 8.0f, wikiH);
        contentY += wikiH;
    }

    /* Main Content Area */
    CGRect contentFrame = CGRectMake(0.0f, contentY, w, MAX(120.0f, h - contentY));
    self.coverGridCollectionView.frame = contentFrame;
    self.listTableView.frame = contentFrame;
    self.stateContainer.frame = contentFrame;
    [self updateScrollViewInsets];
    [self.coverGridCollectionView.collectionViewLayout invalidateLayout];

    /* State Overlay Subviews */
    CGFloat sw = CGRectGetWidth(contentFrame);
    CGFloat sh = CGRectGetHeight(contentFrame);
    CGFloat maxW = MIN(380.0f, MAX(220.0f, sw - 48.0f));
    CGFloat sx = floorf((float)((sw - maxW) * 0.5f));
    CGFloat sy = floorf((float)(sh * 0.28f));
    self.stateTitleLabel.frame = CGRectMake(sx, sy, maxW, 28.0f);
    self.stateDetailLabel.frame = CGRectMake(sx, sy + 34.0f, maxW, 64.0f);
    self.stateActionButton.frame = CGRectMake(floorf((float)((sw - 170.0f) * 0.5f)), sy + 108.0f, 170.0f, 38.0f);
}

#pragma mark - Theme

- (void)handleThemeNotification:(NSNotification *)note {
    (void)note;
    self.themeMode = [K93Theme savedGlobalThemeMode];
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    self.view.backgroundColor = theme.libraryBackgroundColor;
    self.categoryScrollView.backgroundColor = theme.libraryBackgroundColor;
    self.sourceShelfView.backgroundColor = theme.libraryBackgroundColor;
    self.shelfDividerView.backgroundColor = theme.hairlineColor;
    self.catalogBarView.backgroundColor = theme.libraryBackgroundColor;
    self.wikiLangScrollView.backgroundColor = theme.libraryBackgroundColor;
    self.coverGridCollectionView.backgroundColor = theme.libraryBackgroundColor;
    self.listTableView.backgroundColor = theme.libraryBackgroundColor;
    self.listTableView.separatorColor = theme.hairlineColor;
    self.stateContainer.backgroundColor = theme.libraryBackgroundColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = theme.libraryCardColor;
        bar.tintColor = theme.accentColor;
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: theme.textColor};
    }

    for (UIButton *b in self.categoryButtons) {
        BOOL sel = ((K93DiscoverCategory)b.tag == self.activeCategory);
        if (sel) {
            b.backgroundColor = theme.accentColor;
            b.layer.borderColor = theme.accentColor.CGColor;
            [b setTitleColor:theme.onAccentButtonColor forState:UIControlStateNormal];
        } else {
            b.backgroundColor = theme.libraryChipBackgroundColor;
            b.layer.borderColor = theme.hairlineColor.CGColor;
            [b setTitleColor:theme.textColor forState:UIControlStateNormal];
        }
    }

    self.addFeedButton.backgroundColor = theme.libraryCardColor;
    self.addFeedButton.layer.borderColor = theme.accentColor.CGColor;
    [self.addFeedButton setTitleColor:theme.accentColor forState:UIControlStateNormal];

    self.backButton.backgroundColor = theme.libraryCardColor;
    self.backButton.layer.borderColor = theme.hairlineColor.CGColor;
    [self.backButton setTitleColor:theme.accentColor forState:UIControlStateNormal];

    self.breadcrumbLabel.textColor = theme.textColor;

    self.searchContainerView.backgroundColor = theme.libraryCardColor;
    self.searchContainerView.layer.borderColor = theme.hairlineColor.CGColor;
    self.searchIconView.image = [K93GlassAssetFactory vectorIconNamed:@"search" size:14.0f color:theme.secondaryTextColor];
    self.inlineSearchField.textColor = theme.textColor;
    self.inlineSearchField.tintColor = theme.accentColor;
    self.inlineSearchField.keyboardAppearance = theme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    [self updateSearchPlaceholder];

    self.layoutToggleButton.backgroundColor = theme.libraryCardColor;
    self.layoutToggleButton.layer.borderColor = theme.hairlineColor.CGColor;
    NSString *toggleIcon = self.isGridMode ? @"list" : @"grid";
    UIImage *iconImg = [K93GlassAssetFactory vectorIconNamed:toggleIcon size:16.0f color:theme.textColor];
    [self.layoutToggleButton setImage:iconImg forState:UIControlStateNormal];

    self.authButton.backgroundColor = theme.libraryCardColor;
    self.authButton.layer.borderColor = theme.hairlineColor.CGColor;
    [self.authButton setTitleColor:theme.accentColor forState:UIControlStateNormal];

    self.spinner.activityIndicatorViewStyle = theme.isDark ? UIActivityIndicatorViewStyleWhite : UIActivityIndicatorViewStyleGray;

    NSArray<NSString *> *langs = [K93OPDSClient supportedWikisourceLanguages];
    for (NSUInteger i = 0; i < self.wikiLangButtons.count && i < langs.count; i++) {
        UIButton *b = self.wikiLangButtons[i];
        BOOL sel = [langs[i] isEqualToString:self.activeWikisourceLang];
        b.backgroundColor = sel ? theme.accentColor : theme.libraryChipBackgroundColor;
        b.layer.borderColor = (sel ? theme.accentColor : theme.hairlineColor).CGColor;
        [b setTitleColor:(sel ? theme.onAccentButtonColor : theme.textColor) forState:UIControlStateNormal];
    }

    self.stateTitleLabel.textColor = theme.textColor;
    self.stateDetailLabel.textColor = theme.secondaryTextColor;
    self.stateActionButton.backgroundColor = theme.accentColor;
    [self.stateActionButton setTitleColor:theme.onAccentButtonColor forState:UIControlStateNormal];

    [self.sourceShelfView reloadData];
    [self.coverGridCollectionView reloadData];
    [self.listTableView reloadData];
}

- (void)updateSearchPlaceholder {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    NSString *ph = [self currentSearchTemplateURL].length > 0
        ? [NSString stringWithFormat:@"Search %@...", self.activeCatalog.name ?: @"catalog"]
        : @"Filter titles or authors...";
    self.inlineSearchField.attributedPlaceholder =
        [[NSAttributedString alloc] initWithString:ph
                                        attributes:@{NSForegroundColorAttributeName: theme.secondaryTextColor}];
}

#pragma mark - Source Catalogs & Custom Feed Management

- (NSArray<K93OPDSCatalog *> *)loadMergedCustomCatalogs {
    NSMutableArray<K93OPDSCatalog *> *customs = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    /* 1. Custom feeds saved in SQLite custom_opds_feeds */
    NSArray<K93CustomOPDSFeed *> *dbFeeds = [[K93Database sharedDatabase] allCustomOPDSFeeds] ?: @[];
    for (K93CustomOPDSFeed *cf in dbFeeds) {
        if (cf.url.length == 0) continue;
        NSString *key = cf.url.lowercaseString;
        if ([seen containsObject:key]) continue;
        [seen addObject:key];

        K93OPDSCatalog *cat = [[K93OPDSCatalog alloc] init];
        cat.name = cf.title.length > 0 ? cf.title : cf.url;
        cat.urlString = cf.url;
        cat.subtitle = cf.url;
        cat.category = K93DiscoverCategoryCustom;
        cat.isCustom = YES;
        cat.customFeedId = cf.feedId;
        cat.badgeText = @"CUSTOM";
        cat.accentColorRGB = 0x475569;
        K93OPDSCatalog *credMatch = [[K93OPDSClient sharedClient] catalogMatchingURL:cf.url];
        if (credMatch) {
            cat.username = credMatch.username;
            cat.password = credMatch.password;
            cat.requiresAuth = credMatch.requiresAuth || credMatch.hasCredentials;
        }
        [customs addObject:cat];
    }

    /* 2. Custom catalogs added via Web Server (/api/opds) in NSUserDefaults */
    NSMutableSet<NSString *> *builtInURLs = [NSMutableSet set];
    for (K93OPDSCatalog *b in [K93OPDSClient curatedDiscoverCatalogs]) {
        [builtInURLs addObject:b.urlString.lowercaseString];
    }
    for (K93OPDSCatalog *b in [K93OPDSClient defaultFreeCatalogs]) {
        [builtInURLs addObject:b.urlString.lowercaseString];
    }
    for (K93OPDSCatalog *saved in [[K93OPDSClient sharedClient] savedCatalogs]) {
        NSString *key = saved.urlString.lowercaseString;
        if ([builtInURLs containsObject:key] || [seen containsObject:key]) continue;
        [seen addObject:key];
        K93OPDSCatalog *copy = [saved copy];
        copy.category = K93DiscoverCategoryCustom;
        copy.isCustom = YES;
        copy.badgeText = copy.hasCredentials ? @"AUTH" : @"CUSTOM";
        copy.accentColorRGB = 0x475569;
        [customs addObject:copy];
    }
    return customs;
}

- (void)reloadSourcesForActiveCategory {
    self.customCatalogs = [self loadMergedCustomCatalogs];
    NSMutableArray<K93OPDSCatalog *> *list = [NSMutableArray array];
    if (self.activeCategory == K93DiscoverCategoryCustom) {
        [list addObjectsFromArray:self.customCatalogs];
        /* Include Standard Ebooks Patron OPDS quick preset if not already added */
        for (K93OPDSCatalog *preset in [K93OPDSClient optionalPresetCatalogs]) {
            BOOL exists = NO;
            for (K93OPDSCatalog *c in self.customCatalogs) {
                if ([c.urlString.lowercaseString isEqualToString:preset.urlString.lowercaseString]) {
                    exists = YES;
                    break;
                }
            }
            if (!exists) {
                [list addObject:preset];
            }
        }
    } else if (self.activeCategory == K93DiscoverCategoryAll) {
        [list addObjectsFromArray:[K93OPDSClient curatedDiscoverCatalogs]];
        [list addObjectsFromArray:self.customCatalogs];
    } else {
        [list addObjectsFromArray:[K93OPDSClient curatedCatalogsForCategory:self.activeCategory]];
    }
    self.visibleSources = [list copy];
    [self.sourceShelfView reloadData];
}

- (void)selectCategory:(K93DiscoverCategory)category {
    self.activeCategory = category;
    [self reloadSourcesForActiveCategory];
    [self applyTheme];
    if (self.visibleSources.count > 0) {
        [self.sourceShelfView setContentOffset:CGPointZero animated:NO];
    }
}

- (void)handleCategoryButtonTapped:(UIButton *)sender {
    [self selectCategory:(K93DiscoverCategory)sender.tag];
}

- (void)setGridModeEnabled:(BOOL)gridMode {
    self.isGridMode = gridMode;
    self.coverGridCollectionView.hidden = !gridMode;
    self.listTableView.hidden = gridMode;
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    UIImage *iconImg = [K93GlassAssetFactory vectorIconNamed:(gridMode ? @"list" : @"grid")
                                                        size:16.0f
                                                       color:theme.textColor];
    [self.layoutToggleButton setImage:iconImg forState:UIControlStateNormal];
    if (gridMode) {
        [self.coverGridCollectionView reloadData];
    } else {
        [self.listTableView reloadData];
    }
}

- (void)handleLayoutToggleTapped {
    self.userExplicitlyPickedLayout = YES;
    [self setGridModeEnabled:!self.isGridMode];
}

#pragma mark - Open Catalog, Breadcrumb Stack & Live Search

- (nullable NSString *)currentSearchTemplateURL {
    if (self.activeFeed.searchTemplateURL.length > 0) {
        return self.activeFeed.searchTemplateURL;
    }
    if (self.activeCatalog.searchTemplateURL.length > 0) {
        return self.activeCatalog.searchTemplateURL;
    }
    return nil;
}

- (void)openCatalog:(K93OPDSCatalog *)catalog {
    if (!catalog || catalog.urlString.length == 0) return;

    /* If user tapped an unconfigured auth-required preset (e.g. Standard Ebooks Patrons OPDS), prompt to add with credentials */
    if (catalog.requiresAuth && !catalog.hasCredentials && !catalog.isCustom &&
        [catalog.urlString.lowercaseString rangeOfString:@"standardebooks.org/feeds/opds"].location != NSNotFound) {
        [self promptAddCustomCatalogWithInitialName:catalog.name
                                         initialURL:catalog.urlString
                                        initialUser:nil
                                        initialPass:nil
                                     editingCatalog:nil];
        return;
    }

    self.activeCatalog = catalog;
    self.authUsername = catalog.username;
    self.authPassword = catalog.password;
    self.localFilterQuery = @"";
    self.inlineSearchField.text = @"";
    if (catalog.languageCode.length > 0) {
        self.activeWikisourceLang = catalog.languageCode;
    }
    [self.historyStack removeAllObjects];
    [self.sourceShelfView reloadData];

    self.authButton.hidden = !(catalog.isCustom || catalog.requiresAuth || catalog.hasCredentials);
    [self pushAndFetchURL:catalog.urlString
                    title:catalog.name
               formatHint:catalog.formatHint
        searchTemplateURL:catalog.searchTemplateURL
              searchQuery:nil];
}

- (void)pushAndFetchURL:(NSString *)urlString
                  title:(NSString *)title
             formatHint:(K93DiscoverSourceFormat)formatHint
      searchTemplateURL:(nullable NSString *)searchTemplateURL
            searchQuery:(nullable NSString *)searchQuery {
    if (urlString.length == 0) return;

    K93DiscoverHistoryNode *node = [[K93DiscoverHistoryNode alloc] init];
    node.title = title.length > 0 ? title : @"Catalog";
    node.urlString = urlString;
    node.formatHint = formatHint;
    node.searchTemplateURL = searchTemplateURL;
    node.activeSearchQuery = searchQuery;
    [self.historyStack addObject:node];

    [self updateBreadcrumbUI];
    [self fetchCurrentNode];
}

- (void)fetchCurrentNode {
    K93DiscoverHistoryNode *node = self.historyStack.lastObject;
    if (!node) return;

    self.isLoading = YES;
    self.errorMessage = nil;
    self.lastErrorWasAuthRequired = NO;
    [self.spinner startAnimating];
    [self updateStateOverlay];
    [self.view setNeedsLayout];

    NSString *user = self.authUsername;
    NSString *pass = self.authPassword;
    if (user.length == 0 && pass.length == 0) {
        K93OPDSCatalog *matched = [[K93OPDSClient sharedClient] catalogMatchingURL:node.urlString];
        user = matched.username;
        pass = matched.password;
        if (user.length > 0 || pass.length > 0) {
            self.authUsername = user;
            self.authPassword = pass;
        }
    }

    NSUInteger fetchToken = ++self.activeFetchToken;
    __weak typeof(self) weakSelf = self;
    void (^handleResult)(K93OPDSFeed * _Nullable, NSError * _Nullable) = ^(K93OPDSFeed * _Nullable feed, NSError * _Nullable error) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || fetchToken != s.activeFetchToken) return;
        s.isLoading = NO;
        [s.spinner stopAnimating];
        if (error || !feed) {
            s.errorMessage = error.localizedDescription ?: @"Unable to load catalog.";
            s.lastErrorWasAuthRequired = (error.code == 401);
            s.activeFeed = nil;
            s.filteredEntries = @[];
            if (s.lastErrorWasAuthRequired) {
                s.authButton.hidden = NO;
                [s promptFeedLogin];
            }
            [s updateStateOverlay];
            [s.coverGridCollectionView reloadData];
            [s.listTableView reloadData];
            [s.view setNeedsLayout];
            return;
        }

        node.feed = feed;
        if (feed.searchTemplateURL.length > 0) {
            node.searchTemplateURL = feed.searchTemplateURL;
        }
        [s applyActiveFeed:feed];
    };

    if (node.activeSearchQuery.length > 0 && node.searchTemplateURL.length > 0) {
        [[K93OPDSClient sharedClient] searchWithTemplateURL:node.searchTemplateURL
                                                      query:node.activeSearchQuery
                                                 formatHint:node.formatHint
                                                   username:user
                                                   password:pass
                                                 completion:handleResult];
    } else {
        [[K93OPDSClient sharedClient] fetchFeedAtURL:node.urlString
                                          formatHint:node.formatHint
                                            username:user
                                            password:pass
                                          completion:handleResult];
    }
}

- (void)applyActiveFeed:(K93OPDSFeed *)feed {
    self.errorMessage = nil;
    self.lastErrorWasAuthRequired = NO;
    self.activeFeed = feed;

    /* Automatically pick List mode for pure navigation directories (e.g. ManyBooks/Gutenberg root),
     * and Cover Grid mode for publication catalogs unless user explicitly toggled layout. */
    if (!self.userExplicitlyPickedLayout) {
        NSUInteger bookCount = 0;
        for (K93OPDSEntry *e in feed.entries) {
            if (!e.isNavigation) bookCount++;
        }
        BOOL preferGrid = (bookCount > 0);
        [self setGridModeEnabled:preferGrid];
    }

    [self applyLocalFilterAndReload];
    [self updateBreadcrumbUI];
    [self updateSearchPlaceholder];
    [self updateStateOverlay];
    [self.view setNeedsLayout];
}

- (void)applyLocalFilterAndReload {
    NSArray<K93OPDSEntry *> *all = self.activeFeed.entries ?: @[];
    NSString *q = [self.localFilterQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (q.length == 0) {
        self.filteredEntries = all;
    } else {
        NSMutableArray<K93OPDSEntry *> *matched = [NSMutableArray array];
        for (K93OPDSEntry *e in all) {
            if ([e.title rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [e.author rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [e.summary rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [matched addObject:e];
            }
        }
        self.filteredEntries = matched;
    }
    [self.coverGridCollectionView reloadData];
    [self.listTableView reloadData];
    [self.coverGridCollectionView setContentOffset:CGPointZero animated:NO];
    [self.listTableView setContentOffset:CGPointZero animated:NO];
}

- (void)updateBreadcrumbUI {
    self.backButton.hidden = (self.historyStack.count <= 1);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (K93DiscoverHistoryNode *n in self.historyStack) {
        if (n.title.length > 0) [parts addObject:n.title];
    }
    if (parts.count > 0) {
        self.breadcrumbLabel.text = [parts componentsJoinedByString:@" > "];
    } else if (self.activeCatalog.name.length > 0) {
        self.breadcrumbLabel.text = self.activeCatalog.name;
    } else {
        self.breadcrumbLabel.text = @"Discover Books";
    }
    [self.view setNeedsLayout];
}

- (void)handleBreadcrumbBackTapped {
    if (self.historyStack.count <= 1) return;
    self.activeFetchToken++;
    [self.historyStack removeLastObject];
    K93DiscoverHistoryNode *prev = self.historyStack.lastObject;
    self.localFilterQuery = @"";
    self.inlineSearchField.text = prev.activeSearchQuery ?: @"";
    if (prev.feed) {
        self.isLoading = NO;
        [self.spinner stopAnimating];
        [self applyActiveFeed:prev.feed];
    } else {
        [self updateBreadcrumbUI];
        [self fetchCurrentNode];
    }
}

- (void)handleWikisourceLangTapped:(UIButton *)sender {
    NSArray<NSString *> *langs = [K93OPDSClient supportedWikisourceLanguages];
    NSUInteger idx = (NSUInteger)sender.tag;
    if (idx >= langs.count) return;
    NSString *lang = langs[idx];
    self.activeWikisourceLang = lang;
    K93OPDSCatalog *ws = [K93OPDSClient wikisourceCatalogForLanguage:lang];
    [self applyTheme];

    NSString *existingQ = [self.inlineSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (existingQ.length > 0) {
        self.activeCatalog = ws;
        [self.historyStack removeAllObjects];
        [self pushAndFetchURL:ws.urlString
                        title:[NSString stringWithFormat:@"Wikisource %@: %@", lang.uppercaseString, existingQ]
                   formatHint:K93_DISCOVER_FMT_WIKISOURCE_JSON
            searchTemplateURL:ws.searchTemplateURL
                  searchQuery:existingQ];
    } else {
        [self openCatalog:ws];
    }
}

#pragma mark - Inline Search Field (Server OpenSearch + Client-Side Fallback)

- (void)handleSearchFieldChanged:(UITextField *)tf {
    NSString *text = tf.text ?: @"";
    /* Instant client-side filtering when no server search template exists, or clearing restores full feed */
    if ([self currentSearchTemplateURL].length == 0 || text.length == 0) {
        self.localFilterQuery = text;
        [self applyLocalFilterAndReload];
        [self updateStateOverlay];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    NSString *q = [textField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (q.length == 0) {
        self.localFilterQuery = @"";
        [self applyLocalFilterAndReload];
        [self updateStateOverlay];
        return YES;
    }

    NSString *tmpl = [self currentSearchTemplateURL];
    if (tmpl.length > 0) {
        self.localFilterQuery = @"";
        K93DiscoverSourceFormat hint = self.activeCatalog ? self.activeCatalog.formatHint : K93_DISCOVER_FMT_AUTO;
        if (hint == K93_DISCOVER_FMT_OPDS1_XML || hint == K93_DISCOVER_FMT_OPDS2_JSON) {
            /* Let search results auto-detect cleanly */
            hint = K93_DISCOVER_FMT_AUTO;
        }
        [self pushAndFetchURL:tmpl
                        title:[NSString stringWithFormat:@"Search: %@", q]
                   formatHint:hint
            searchTemplateURL:tmpl
                  searchQuery:q];
    } else {
        self.localFilterQuery = q;
        [self applyLocalFilterAndReload];
        [self updateStateOverlay];
    }
    return YES;
}

#pragma mark - State Overlay

- (void)updateStateOverlay {
    if (self.isLoading) {
        self.stateContainer.hidden = NO;
        self.stateTitleLabel.text = @"Loading Catalog...";
        self.stateDetailLabel.text = self.activeCatalog.name ?: self.historyStack.lastObject.title ?: @"Connecting";
        self.stateActionButton.hidden = YES;
        return;
    }
    if (self.errorMessage.length > 0 && !self.activeFeed) {
        self.stateContainer.hidden = NO;
        self.stateTitleLabel.text = self.lastErrorWasAuthRequired ? @"Sign In Required" : @"Could Not Load Catalog";
        self.stateDetailLabel.text = self.errorMessage;
        [self.stateActionButton setTitle:(self.lastErrorWasAuthRequired ? @"Sign In" : @"Retry")
                                forState:UIControlStateNormal];
        self.stateActionButton.hidden = NO;
        return;
    }
    if (self.activeFeed && self.filteredEntries.count == 0) {
        self.stateContainer.hidden = NO;
        self.stateTitleLabel.text = (self.localFilterQuery.length > 0) ? @"No Matching Titles" : @"Empty Catalog";
        self.stateDetailLabel.text = (self.localFilterQuery.length > 0)
            ? @"Try a different filter term or clear the search bar."
            : @"This feed returned no entries.";
        [self.stateActionButton setTitle:(self.localFilterQuery.length > 0 ? @"Clear Filter" : @"Reload")
                                forState:UIControlStateNormal];
        self.stateActionButton.hidden = NO;
        return;
    }
    self.stateContainer.hidden = YES;
}

- (void)stateActionTapped {
    if (self.lastErrorWasAuthRequired) {
        [self promptFeedLogin];
    } else if (self.localFilterQuery.length > 0) {
        self.inlineSearchField.text = @"";
        self.localFilterQuery = @"";
        [self applyLocalFilterAndReload];
        [self updateStateOverlay];
    } else {
        [self fetchCurrentNode];
    }
}

#pragma mark - Public Preview / Testing Seeding Helpers

- (void)displayFeed:(K93OPDSFeed *)feed forSourceTitle:(nullable NSString *)title {
    if (!self.isViewLoaded) {
        (void)self.view;
    }
    self.activeFetchToken++;
    self.didAutoLoadInitialSource = YES;
    self.isLoading = NO;
    [self.spinner stopAnimating];
    [self.historyStack removeAllObjects];
    K93DiscoverHistoryNode *node = [[K93DiscoverHistoryNode alloc] init];
    node.title = title.length > 0 ? title : (feed.title.length > 0 ? feed.title : @"Discover");
    node.urlString = feed.baseURL ?: @"";
    node.searchTemplateURL = feed.searchTemplateURL;
    node.feed = feed;
    [self.historyStack addObject:node];
    [self applyActiveFeed:feed];
}

- (void)seedOfflinePreviewCatalog {
    if (!self.isViewLoaded) {
        (void)self.view;
    }
    NSArray<NSDictionary *> *samples = @[
        @{@"title": @"Pride and Prejudice", @"author": @"Jane Austen", @"fmt": @"EPUB", @"lang": @"en",
          @"sum": @"A comedy of manners exploring marriage, social standing, and first impressions in Regency England."},
        @{@"title": @"Moby-Dick", @"author": @"Herman Melville", @"fmt": @"EPUB", @"lang": @"en",
          @"sum": @"Sailor Ishmael chronicles Captain Ahab's obsessive voyage aboard the whaling ship Pequod."},
        @{@"title": @"Beowulf", @"author": @"Old English Epic", @"fmt": @"EPUB", @"lang": @"en",
          @"sum": @"The heroic Geatish warrior Beowulf confronts Grendel and a fiery dragon in Anglo-Saxon verse."},
        @{@"title": @"Frankenstein", @"author": @"Mary Shelley", @"fmt": @"EPUB", @"lang": @"en",
          @"sum": @"Victor Frankenstein gives life to a creature in an ambitious scientific experiment with tragic consequences."},
        @{@"title": @"The Odyssey", @"author": @"Homer", @"fmt": @"EPUB", @"lang": @"en",
          @"sum": @"Odysseus journeys ten years across the Mediterranean to return home to Ithaca after the fall of Troy."},
        @{@"title": @"Calculus Volume 1", @"author": @"OpenStax", @"fmt": @"PDF", @"lang": @"en",
          @"sum": @"Peer-reviewed open textbook covering limits, derivatives, and integration for university courses."},
        @{@"title": @"Pan Tadeusz", @"author": @"Adam Mickiewicz", @"fmt": @"EPUB", @"lang": @"pl",
          @"sum": @"Polish national epic poem portraying gentry life in Lithuania on the eve of 1812."},
        @{@"title": @"Count of Monte Cristo", @"author": @"Alexandre Dumas", @"fmt": @"MP3", @"lang": @"en", @"dur": @"49:43:15",
          @"sum": @"Falsely imprisoned Edmond Dantes escapes Chateau d'If and pursues justice across Europe."},
        @{@"title": @"Meditations", @"author": @"Marcus Aurelius", @"fmt": @"EPUB", @"lang": @"en",
          @"sum": @"Private Stoic reflections written on campaign by Roman Emperor Marcus Aurelius."},
        @{@"title": @"Dracula", @"author": @"Bram Stoker", @"fmt": @"EPUB", @"lang": @"en",
          @"sum": @"Epistolary Gothic horror recounting Count Dracula's arrival from Transylvania to Victorian England."}
    ];

    K93OPDSFeed *feed = [[K93OPDSFeed alloc] init];
    feed.title = @"Standard Ebooks";
    feed.baseURL = @"https://standardebooks.org/feeds/atom/new-releases";
    feed.searchTemplateURL = @"https://standardebooks.org/opensearch";
    feed.detectedFormat = K93_DISCOVER_FMT_OPDS1_XML;

    NSMutableArray<K93OPDSEntry *> *entries = [NSMutableArray arrayWithCapacity:samples.count];
    for (NSDictionary *d in samples) {
        K93OPDSEntry *e = [[K93OPDSEntry alloc] init];
        e.title = d[@"title"];
        e.author = d[@"author"];
        e.summary = d[@"sum"];
        e.formatBadge = d[@"fmt"];
        e.language = d[@"lang"];
        e.duration = d[@"dur"];
        e.downloadURL = [NSString stringWithFormat:@"https://example.org/books/%@.%@",
                         [e.title.lowercaseString stringByReplacingOccurrencesOfString:@" " withString:@"-"],
                         e.formatBadge.lowercaseString];
        e.isNavigation = NO;
        [entries addObject:e];
    }
    feed.entries = entries;

    self.activeCategory = K93DiscoverCategoryAll;
    [self reloadSourcesForActiveCategory];
    self.activeCatalog = self.visibleSources.firstObject;
    self.userExplicitlyPickedLayout = YES;
    [self setGridModeEnabled:YES];
    [self displayFeed:feed forSourceTitle:@"Standard Ebooks"];
    [self applyTheme];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
}

#pragma mark - Catalogs Menu (Floating Top-Left Pill) & Custom Feed Prompts

- (void)presentCatalogsMenuFromSourceView:(nullable UIView *)sourceView rect:(CGRect)rect {
    [self reloadSourcesForActiveCategory];
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;

    [actions addObject:[K93MenuAction actionWithTitle:@"Add Custom Feed"
                                             subtitle:@"OPDS 1.2 / 2.0 with optional Basic Auth"
                                           detailText:nil
                                             iconName:@"plus"
                                                style:K93MenuActionStyleDefault
                                              checked:NO
                                              handler:^{
        [weakSelf promptAddCustomCatalog];
    }]];

    [actions addObject:[K93MenuAction sectionHeaderWithTitle:@"Curated Sources"]];
    for (K93OPDSCatalog *cat in [K93OPDSClient curatedDiscoverCatalogs]) {
        BOOL isCurrent = (self.activeCatalog && [self.activeCatalog.urlString isEqualToString:cat.urlString]);
        [actions addObject:[K93MenuAction actionWithTitle:cat.name
                                                 subtitle:cat.subtitle
                                               detailText:cat.badgeText
                                                 iconName:@"book"
                                                    style:K93MenuActionStyleDefault
                                                  checked:isCurrent
                                                  handler:^{
            [weakSelf openCatalog:cat];
        }]];
    }

    if (self.customCatalogs.count > 0) {
        [actions addObject:[K93MenuAction sectionHeaderWithTitle:@"Custom Catalogs"]];
        for (K93OPDSCatalog *cf in self.customCatalogs) {
            BOOL isCurrent = (self.activeCatalog && [self.activeCatalog.urlString isEqualToString:cf.urlString]);
            [actions addObject:[K93MenuAction actionWithTitle:cf.name
                                                     subtitle:cf.urlString
                                                   detailText:(cf.hasCredentials ? @"Auth" : nil)
                                                     iconName:@"web"
                                                        style:K93MenuActionStyleDefault
                                                      checked:isCurrent
                                                      handler:^{
                [weakSelf openCatalog:cf];
            }]];
        }
    }

    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];
    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"Discover Sources"
                                     message:nil
                                     actions:actions
                                  sourceView:sourceView
                                  sourceRect:rect
                                       theme:theme];
}

- (void)presentValidationAlertWithTitle:(NSString *)title message:(NSString *)message {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    [K93ThemedAlertController presentNoticeFrom:self
                                          title:title
                                        message:message
                                        okTitle:@"OK"
                                          theme:theme
                                     completion:nil];
}

- (void)promptAddCustomCatalog {
    [self promptAddCustomCatalogWithInitialName:nil
                                     initialURL:nil
                                    initialUser:nil
                                    initialPass:nil
                                 editingCatalog:nil];
}

- (void)promptAddCustomCatalogWithInitialName:(nullable NSString *)initialName
                                   initialURL:(nullable NSString *)initialURL
                                  initialUser:(nullable NSString *)initialUser
                                  initialPass:(nullable NSString *)initialPass
                               editingCatalog:(nullable K93OPDSCatalog *)editingCatalog {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];

    K93PromptFieldConfig *titleField = [K93PromptFieldConfig fieldWithPlaceholder:@"e.g. Calibre-Web, Komga, Standard Ebooks Patron"
                                                                      initialText:(initialName ?: @"")
                                                                     keyboardType:UIKeyboardTypeDefault];
    titleField.label = @"Catalog Title";
    titleField.autocapitalizationType = UITextAutocapitalizationTypeWords;

    K93PromptFieldConfig *urlField = [K93PromptFieldConfig fieldWithPlaceholder:@"https://example.org/opds"
                                                                    initialText:(initialURL ?: @"")
                                                                   keyboardType:UIKeyboardTypeURL];
    urlField.label = @"OPDS 1.2 / 2.0 Feed URL";
    urlField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    urlField.autocorrectionType = UITextAutocorrectionTypeNo;

    K93PromptFieldConfig *userField = [K93PromptFieldConfig fieldWithPlaceholder:@"Optional (HTTP Basic Auth)"
                                                                     initialText:(initialUser ?: @"")
                                                                    keyboardType:UIKeyboardTypeDefault];
    userField.label = @"Username (Optional)";
    userField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    userField.autocorrectionType = UITextAutocorrectionTypeNo;

    K93PromptFieldConfig *passField = [K93PromptFieldConfig fieldWithPlaceholder:@"Optional"
                                                                     initialText:(initialPass ?: @"")
                                                                    keyboardType:UIKeyboardTypeDefault];
    passField.label = @"Password (Optional)";
    passField.secureTextEntry = YES;
    passField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    passField.autocorrectionType = UITextAutocorrectionTypeNo;

    BOOL isEdit = (editingCatalog != nil);
    K93ThemedPromptController *prompt =
        [[K93ThemedPromptController alloc] initWithTitle:(isEdit ? @"Edit Custom Feed" : @"Add Custom Feed")
                                                 message:@"Enter an http:// or https:// OPDS 1.2/2.0 feed URL and optional HTTP Basic Auth."
                                                  fields:@[titleField, urlField, userField, passField]
                                            confirmTitle:(isEdit ? @"Save" : @"Add")
                                             cancelTitle:@"Cancel"
                                                   theme:theme];
    __weak typeof(self) weakSelf = self;
    prompt.onSubmit = ^(NSArray<NSString *> *values) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || values.count < 2) return;
        NSString *rawTitle = [values[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *rawURL = [values[1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *rawUser = (values.count > 2) ? [values[2] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
        NSString *rawPass = (values.count > 3) ? (values[3] ?: @"") : @"";

        if (!k93_discover_isValidFeedURL(rawURL)) {
            [s presentValidationAlertWithTitle:@"Invalid URL"
                                       message:@"Feed URL must start with http:// or https:// and include a valid host."];
            return;
        }
        NSString *finalTitle = rawTitle;
        if (finalTitle.length == 0) {
            NSURL *parsed = [NSURL URLWithString:rawURL];
            finalTitle = (parsed.host.length > 0) ? parsed.host : @"Custom Feed";
        }

        if (editingCatalog) {
            [s removeCustomCatalog:editingCatalog];
        }
        /* Remove any prior duplicate entries for rawURL so credentials never shadow */
        NSArray<K93OPDSCatalog *> *existingSaved = [[K93OPDSClient sharedClient] savedCatalogs];
        for (NSInteger i = (NSInteger)existingSaved.count - 1; i >= 0; i--) {
            if ([existingSaved[(NSUInteger)i].urlString.lowercaseString isEqualToString:rawURL.lowercaseString]) {
                [[K93OPDSClient sharedClient] removeCatalogAtIndex:(NSUInteger)i];
            }
        }

        [[K93Database sharedDatabase] addCustomOPDSFeedWithTitle:finalTitle url:rawURL];
        [[K93OPDSClient sharedClient] addCatalogWithName:finalTitle
                                               urlString:rawURL
                                                username:(rawUser.length > 0 ? rawUser : nil)
                                                password:(rawPass.length > 0 ? rawPass : nil)];
        [s reloadSourcesForActiveCategory];

        /* Immediately open the newly saved custom catalog */
        for (K93OPDSCatalog *c in s.customCatalogs) {
            if ([c.urlString.lowercaseString isEqualToString:rawURL.lowercaseString]) {
                [s openCatalog:c];
                break;
            }
        }
    };
    [prompt presentFromViewController:self];
}

- (void)removeCustomCatalog:(K93OPDSCatalog *)catalog {
    if (!catalog) return;
    if (catalog.customFeedId > 0) {
        [[K93Database sharedDatabase] deleteCustomOPDSFeedWithId:catalog.customFeedId];
    } else if (catalog.urlString.length > 0) {
        [[K93Database sharedDatabase] deleteCustomOPDSFeedWithURL:catalog.urlString];
    }
    NSArray<K93OPDSCatalog *> *saved = [[K93OPDSClient sharedClient] savedCatalogs];
    for (NSInteger i = (NSInteger)saved.count - 1; i >= 0; i--) {
        if ([saved[(NSUInteger)i].urlString.lowercaseString isEqualToString:catalog.urlString.lowercaseString]) {
            [[K93OPDSClient sharedClient] removeCatalogAtIndex:(NSUInteger)i];
        }
    }
    if (self.activeCatalog && [self.activeCatalog.urlString.lowercaseString isEqualToString:catalog.urlString.lowercaseString]) {
        self.authUsername = nil;
        self.authPassword = nil;
    }
    [self reloadSourcesForActiveCategory];
}

- (void)handleSourceShelfLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [gr locationInView:self.sourceShelfView];
    NSIndexPath *ip = [self.sourceShelfView indexPathForItemAtPoint:pt];
    if (!ip || (NSUInteger)ip.item >= self.visibleSources.count) return;
    K93OPDSCatalog *cat = self.visibleSources[(NSUInteger)ip.item];
    if (!cat.isCustom) return;

    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    __weak typeof(self) weakSelf = self;
    NSArray<K93MenuAction *> *actions = @[
        [K93MenuAction actionWithTitle:@"Edit Feed & Credentials"
                              iconName:@"info"
                                 style:K93MenuActionStyleDefault
                               handler:^{
            [weakSelf promptAddCustomCatalogWithInitialName:cat.name
                                                 initialURL:cat.urlString
                                                initialUser:cat.username
                                                initialPass:cat.password
                                             editingCatalog:cat];
        }],
        [K93MenuAction actionWithTitle:@"Delete Custom Feed"
                              iconName:@"trash"
                                 style:K93MenuActionStyleDestructive
                               handler:^{
            [weakSelf removeCustomCatalog:cat];
        }],
        [K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]
    ];
    UICollectionViewCell *cell = [self.sourceShelfView cellForItemAtIndexPath:ip];
    [K93ThemedMenuController presentMenuFrom:self
                                       title:cat.name
                                     message:cat.urlString
                                     actions:actions
                                  sourceView:cell
                                  sourceRect:(cell ? cell.bounds : CGRectZero)
                                       theme:theme];
}

- (void)promptFeedLogin {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    K93PromptFieldConfig *userField = [K93PromptFieldConfig fieldWithPlaceholder:@"Username or Email"
                                                                     initialText:(self.authUsername ?: @"")
                                                                    keyboardType:UIKeyboardTypeDefault];
    userField.label = @"Username";
    userField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    userField.autocorrectionType = UITextAutocorrectionTypeNo;

    K93PromptFieldConfig *passField = [K93PromptFieldConfig fieldWithPlaceholder:@"Password"
                                                                     initialText:(self.authPassword ?: @"")
                                                                    keyboardType:UIKeyboardTypeDefault];
    passField.label = @"Password";
    passField.secureTextEntry = YES;
    passField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    passField.autocorrectionType = UITextAutocorrectionTypeNo;

    __weak typeof(self) weakSelf = self;
    [K93ThemedPromptController presentTwoFieldPromptFrom:self
                                                   title:@"Catalog Login"
                                                 message:[NSString stringWithFormat:@"Enter HTTP Basic Auth credentials for %@.",
                                                          self.activeCatalog.name ?: @"this catalog"]
                                              firstField:userField
                                             secondField:passField
                                            confirmTitle:@"Sign In"
                                                   theme:theme
                                                onSubmit:^(NSString *firstValue, NSString *secondValue) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        NSString *user = [firstValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *pass = secondValue ?: @"";
        s.authUsername = user.length > 0 ? user : nil;
        s.authPassword = pass.length > 0 ? pass : nil;
        NSString *targetURL = s.historyStack.lastObject.urlString ?: s.activeCatalog.urlString;
        if (targetURL.length > 0) {
            [[K93OPDSClient sharedClient] updateCredentialsForURL:targetURL
                                                         username:s.authUsername
                                                         password:s.authPassword];
            [s fetchCurrentNode];
        }
    }];
}

#pragma mark - Book Detail Sheet & Open Book Integration

- (void)presentDetailSheetForEntry:(K93OPDSEntry *)entry {
    if (!entry) return;
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    UIImage *cover = (entry.coverURL.length > 0) ? [self.coverCache cachedImageForURL:entry.coverURL] : nil;
    if (!cover) {
        cover = k93_discover_fallbackCoverForEntry(entry, CGSizeMake(140.0f, 210.0f));
    }

    K93DiscoverBookDetailSheet *sheet =
        [[K93DiscoverBookDetailSheet alloc] initWithEntry:entry
                                               coverImage:cover
                                                 username:self.authUsername
                                                 password:self.authPassword
                                                    theme:theme];
    __weak typeof(self) weakSelf = self;
    sheet.onOpenSavedBook = ^(K93Book *book) {
        [weakSelf openDownloadedBook:book];
    };
    [sheet presentFromViewController:self];
}

- (void)openDownloadedBook:(K93Book *)book {
    if (!book) return;
    if (self.onOpenBook) {
        self.onOpenBook(book);
        return;
    }
    UIViewController *p = self.parentViewController;
    while (p) {
        if ([p isKindOfClass:[K93RootShellViewController class]]) {
            K93RootShellViewController *shell = (K93RootShellViewController *)p;
            [shell.libraryViewController openBook:book];
            return;
        }
        p = p.parentViewController;
    }
}

- (void)handleEntrySelected:(K93OPDSEntry *)entry {
    if (!entry) return;
    if (!entry.isNavigation && ([entry primaryAcquisitionLink] != nil || entry.downloadURL.length > 0)) {
        [self presentDetailSheetForEntry:entry];
        return;
    }
    K93OPDSLink *nav = [entry primaryNavigationLink];
    NSString *navURL = nav.href ?: entry.navigationURL;
    if (navURL.length > 0) {
        [self pushAndFetchURL:navURL
                        title:entry.title
                   formatHint:K93_DISCOVER_FMT_AUTO
            searchTemplateURL:[self currentSearchTemplateURL]
                  searchQuery:nil];
    }
}

- (void)handleLoadNextPage {
    if (self.activeFeed.nextPageURL.length == 0) return;
    [self pushAndFetchURL:self.activeFeed.nextPageURL
                    title:[NSString stringWithFormat:@"%@ (Page %lu)",
                           self.activeCatalog.name ?: @"Catalog",
                           (unsigned long)(self.historyStack.count + 1)]
               formatHint:(self.activeCatalog ? self.activeCatalog.formatHint : K93_DISCOVER_FMT_AUTO)
        searchTemplateURL:[self currentSearchTemplateURL]
              searchQuery:nil];
}

#pragma mark - UICollectionViewDataSource & Delegate (Source Shelf + Cover Grid)

- (BOOL)showsLoadMoreCell {
    return (self.localFilterQuery.length == 0 && self.activeFeed.nextPageURL.length > 0);
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)section;
    if (collectionView == self.sourceShelfView) {
        return (NSInteger)self.visibleSources.count;
    }
    NSInteger count = (NSInteger)self.filteredEntries.count;
    if ([self showsLoadMoreCell]) count += 1;
    return count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    if (collectionView == self.sourceShelfView) {
        K93DiscoverSourceCardCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"K93SourceCard" forIndexPath:indexPath];
        K93OPDSCatalog *cat = self.visibleSources[(NSUInteger)indexPath.item];
        BOOL sel = (self.activeCatalog != nil &&
                    ([self.activeCatalog.urlString isEqualToString:cat.urlString] ||
                     (cat.formatHint == K93_DISCOVER_FMT_WIKISOURCE_JSON && [self isViewingWikisource])));
        [cell configureWithCatalog:cat selected:sel theme:theme];
        return cell;
    }

    K93DiscoverBookGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"K93DiscoverBookGridCell" forIndexPath:indexPath];
    if ((NSUInteger)indexPath.item >= self.filteredEntries.count) {
        [cell configureLoadMoreWithTheme:theme];
        return cell;
    }

    K93OPDSEntry *entry = self.filteredEntries[(NSUInteger)indexPath.item];
    NSString *coverURL = entry.coverURL;
    cell.representedCoverURL = coverURL;

    UIImage *cover = (coverURL.length > 0) ? [self.coverCache cachedImageForURL:coverURL] : nil;
    if (!cover) {
        cover = k93_discover_fallbackCoverForEntry(entry, CGSizeMake(150.0f, 220.0f));
        if (coverURL.length > 0) {
            __weak K93DiscoverBookGridCell *weakCell = cell;
            [self.coverCache fetchCoverURL:coverURL
                                  maxPixel:240.0f
                                  username:self.authUsername
                                  password:self.authPassword
                                completion:^(UIImage * _Nullable image) {
                if (!image) return;
                K93DiscoverBookGridCell *sc = weakCell;
                if (sc && [sc.representedCoverURL isEqualToString:coverURL]) {
                    sc.coverImageView.image = image;
                }
            }];
        }
    }
    [cell configureWithEntry:entry coverImage:cover theme:theme];
    return cell;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)collectionViewLayout;
    (void)indexPath;
    if (collectionView == self.sourceShelfView) {
        return CGSizeMake(204.0f, 76.0f);
    }
    /* Strict 4 cols portrait (768 pt) / 5 cols landscape (1024 pt), integer-snapped */
    CGFloat w = floorf((float)CGRectGetWidth(collectionView.bounds));
    BOOL isLandscape = (w >= 900.0f);
    NSInteger cols = isLandscape ? 5 : 4;
    CGFloat sideInset = 16.0f;
    CGFloat gap = 14.0f;
    CGFloat itemW = floorf((float)((w - sideInset * 2.0f - gap * (cols - 1)) / (CGFloat)cols));
    itemW = MAX(116.0f, itemW);
    CGFloat coverH = floorf((float)(itemW * 1.46f));
    return CGSizeMake(itemW, coverH + 54.0f);
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (collectionView == self.sourceShelfView) {
        if ((NSUInteger)indexPath.item < self.visibleSources.count) {
            self.userExplicitlyPickedLayout = NO;
            [self openCatalog:self.visibleSources[(NSUInteger)indexPath.item]];
        }
        return;
    }
    if ((NSUInteger)indexPath.item >= self.filteredEntries.count) {
        [self handleLoadNextPage];
        return;
    }
    [self handleEntrySelected:self.filteredEntries[(NSUInteger)indexPath.item]];
}

#pragma mark - UITableViewDataSource & Delegate (List View)

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    NSInteger count = (NSInteger)self.filteredEntries.count;
    if ([self showsLoadMoreCell]) count += 1;
    return count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93DiscoverListCell *cell = [tableView dequeueReusableCellWithIdentifier:@"K93DiscoverListCell" forIndexPath:indexPath];
    K93Theme *theme = [K93Theme themeForMode:self.themeMode];
    cell.backgroundColor = theme.libraryCardColor;
    cell.contentView.backgroundColor = theme.libraryCardColor;
    cell.thumbImageView.layer.borderColor = theme.hairlineColor.CGColor;
    cell.titleLabel.textColor = theme.textColor;
    cell.subtitleLabel.textColor = theme.secondaryTextColor;
    cell.showsFormatPill = NO;

    if ((NSUInteger)indexPath.row >= self.filteredEntries.count) {
        cell.representedCoverURL = nil;
        cell.thumbImageView.image = [K93GlassAssetFactory vectorIconNamed:@"plus" size:18.0f color:theme.accentColor];
        cell.thumbImageView.contentMode = UIViewContentModeCenter;
        cell.titleLabel.text = @"Load Next Page";
        cell.titleLabel.textColor = theme.accentColor;
        cell.subtitleLabel.text = self.activeFeed.nextPageURL ?: @"";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    K93OPDSEntry *entry = self.filteredEntries[(NSUInteger)indexPath.row];
    cell.thumbImageView.contentMode = UIViewContentModeScaleAspectFill;
    cell.titleLabel.text = entry.title;

    NSString *coverURL = entry.coverURL;
    cell.representedCoverURL = coverURL;
    UIImage *thumb = (coverURL.length > 0) ? [self.coverCache cachedImageForURL:coverURL] : nil;
    if (!thumb) {
        thumb = k93_discover_fallbackCoverForEntry(entry, CGSizeMake(48.0f, 70.0f));
        if (coverURL.length > 0) {
            __weak K93DiscoverListCell *weakCell = cell;
            [self.coverCache fetchCoverURL:coverURL
                                  maxPixel:120.0f
                                  username:self.authUsername
                                  password:self.authPassword
                                completion:^(UIImage * _Nullable image) {
                if (!image) return;
                K93DiscoverListCell *sc = weakCell;
                if (sc && [sc.representedCoverURL isEqualToString:coverURL]) {
                    sc.thumbImageView.image = image;
                }
            }];
        }
    }
    cell.thumbImageView.image = thumb;

    if (!entry.isNavigation && ([entry primaryAcquisitionLink] != nil || entry.downloadURL.length > 0)) {
        NSString *fmt = entry.formatBadge.length > 0
            ? entry.formatBadge.uppercaseString
            : ([entry primaryAcquisitionLink].suggestedExtension.uppercaseString ?: @"EPUB");
        cell.subtitleLabel.text = entry.author.length > 0
            ? (entry.duration.length > 0 ? [NSString stringWithFormat:@"%@ | %@", entry.author, entry.duration] : entry.author)
            : (entry.summary.length > 0 ? entry.summary : @"Tap for details and download");
        cell.formatPill.text = fmt;
        cell.formatPill.backgroundColor = k93_discover_badgeColorForFormat(fmt);
        cell.showsFormatPill = YES;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        cell.subtitleLabel.text = entry.summary.length > 0 ? entry.summary : @"Browse section";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row >= self.filteredEntries.count) {
        [self handleLoadNextPage];
        return;
    }
    [self handleEntrySelected:self.filteredEntries[(NSUInteger)indexPath.row]];
}

@end
