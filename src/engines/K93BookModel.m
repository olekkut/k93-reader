#import "K93BookModel.h"
#import <math.h>
#import <time.h>

K93BookFormat K93BookFormatFromPath(NSString *path) {
    if (path.length == 0) {
        return K93BookFormatUnknown;
    }
    NSString *lowerPath = path.lowercaseString;
    if ([lowerPath hasSuffix:@".fb2.zip"]) {
        return K93BookFormatFB2;
    }
    NSString *ext = path.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"epub"]) {
        return K93BookFormatEPUB;
    } else if ([ext isEqualToString:@"pdf"]) {
        return K93BookFormatPDF;
    } else if ([ext isEqualToString:@"cbz"]) {
        return K93BookFormatCBZ;
    } else if ([ext isEqualToString:@"md"] || [ext isEqualToString:@"markdown"]) {
        return K93BookFormatMD;
    } else if ([ext isEqualToString:@"txt"] || [ext isEqualToString:@"text"]) {
        return K93BookFormatTXT;
    } else if ([ext isEqualToString:@"djvu"] || [ext isEqualToString:@"djv"]) {
        return K93BookFormatDjVu;
    } else if ([ext isEqualToString:@"fb2"]) {
        return K93BookFormatFB2;
    } else if ([ext isEqualToString:@"mobi"] || [ext isEqualToString:@"prc"] || [ext isEqualToString:@"azw"]) {
        return K93BookFormatMOBI;
    } else if ([ext isEqualToString:@"rtf"]) {
        return K93BookFormatRTF;
    } else if ([ext isEqualToString:@"html"] || [ext isEqualToString:@"htm"]) {
        return K93BookFormatHTML;
    } else if ([ext isEqualToString:@"docx"]) {
        return K93BookFormatDOCX;
    } else if ([ext isEqualToString:@"m4b"]) {
        return K93BookFormatM4B;
    } else if ([ext isEqualToString:@"mp3"]) {
        return K93BookFormatMP3;
    }
    return K93BookFormatUnknown;
}

BOOL K93BookFormatIsAudiobook(K93BookFormat format) {
    return (format == K93BookFormatM4B || format == K93BookFormatMP3);
}

K93MediaScope K93MediaScopeForBookFormat(K93BookFormat format) {
    switch (format) {
        case K93BookFormatEPUB:
        case K93BookFormatFB2:
        case K93BookFormatMOBI:
        case K93BookFormatRTF:
        case K93BookFormatMD:
        case K93BookFormatTXT:
        case K93BookFormatHTML:
        case K93BookFormatDOCX:
            return K93MediaScopeBooks;
        case K93BookFormatPDF:
        case K93BookFormatDjVu:
            return K93MediaScopeDocuments;
        case K93BookFormatCBZ:
            return K93MediaScopeComics;
        case K93BookFormatM4B:
        case K93BookFormatMP3:
            return K93MediaScopeAudio;
        default:
            return K93MediaScopeBooks;
    }
}

NSString *K93CropRectToString(CGRect rect) {
    if (rect.size.width <= 0.001 || rect.size.height <= 0.001) {
        return @"";
    }
    CGFloat x = fmax(0.0, fmin(1.0, rect.origin.x));
    CGFloat y = fmax(0.0, fmin(1.0, rect.origin.y));
    CGFloat w = fmax(0.01, fmin(1.0 - x, rect.size.width));
    CGFloat h = fmax(0.01, fmin(1.0 - y, rect.size.height));
    return [NSString stringWithFormat:@"%.4f,%.4f,%.4f,%.4f", (double)x, (double)y, (double)w, (double)h];
}

CGRect K93CropRectFromString(NSString *str) {
    if (str.length == 0) return CGRectZero;
    NSArray<NSString *> *parts = [str componentsSeparatedByString:@","];
    if (parts.count != 4) return CGRectZero;
    double x = [parts[0] doubleValue];
    double y = [parts[1] doubleValue];
    double w = [parts[2] doubleValue];
    double h = [parts[3] doubleValue];
    if (isnan(x) || isnan(y) || isnan(w) || isnan(h) || w <= 0.001 || h <= 0.001) {
        return CGRectZero;
    }
    if (x < 0.0) x = 0.0;
    if (y < 0.0) y = 0.0;
    if (x >= 1.0 || y >= 1.0) return CGRectZero;
    if (w > 1.0 - x) w = 1.0 - x;
    if (h > 1.0 - y) h = 1.0 - y;
    return CGRectMake((CGFloat)x, (CGFloat)y, (CGFloat)w, (CGFloat)h);
}

NSString *K93BookFormatBadgeTitle(K93BookFormat format) {
    switch (format) {
        case K93BookFormatEPUB: return @"EPUB";
        case K93BookFormatPDF:  return @"PDF";
        case K93BookFormatCBZ:  return @"CBZ";
        case K93BookFormatMD:   return @"MD";
        case K93BookFormatTXT:  return @"TXT";
        case K93BookFormatDjVu: return @"DJVU";
        case K93BookFormatFB2:  return @"FB2";
        case K93BookFormatMOBI: return @"MOBI";
        case K93BookFormatRTF:  return @"RTF";
        case K93BookFormatHTML: return @"HTML";
        case K93BookFormatDOCX: return @"DOCX";
        case K93BookFormatM4B:  return @"M4B";
        case K93BookFormatMP3:  return @"MP3";
        default:                return @"DOC";
    }
}

NSString *K93BookFormatCategoryBadgeTitle(K93BookFormat format) {
    if (K93BookFormatIsAudiobook(format)) {
        return @"AUDIO";
    }
    return K93BookFormatBadgeTitle(format);
}

NSString *K93BookFormatString(K93BookFormat format) {
    return K93BookFormatBadgeTitle(format).lowercaseString;
}

K93BookFormat K93BookFormatFromString(NSString *str) {
    NSString *lower = str.lowercaseString;
    if ([lower isEqualToString:@"epub"]) return K93BookFormatEPUB;
    if ([lower isEqualToString:@"pdf"])  return K93BookFormatPDF;
    if ([lower isEqualToString:@"cbz"])  return K93BookFormatCBZ;
    if ([lower isEqualToString:@"md"] || [lower isEqualToString:@"markdown"]) return K93BookFormatMD;
    if ([lower isEqualToString:@"txt"] || [lower isEqualToString:@"text"]) return K93BookFormatTXT;
    if ([lower isEqualToString:@"djvu"] || [lower isEqualToString:@"djv"]) return K93BookFormatDjVu;
    if ([lower isEqualToString:@"fb2"] || [lower isEqualToString:@"fb2.zip"]) return K93BookFormatFB2;
    if ([lower isEqualToString:@"mobi"] || [lower isEqualToString:@"prc"] || [lower isEqualToString:@"azw"]) return K93BookFormatMOBI;
    if ([lower isEqualToString:@"rtf"])  return K93BookFormatRTF;
    if ([lower isEqualToString:@"html"] || [lower isEqualToString:@"htm"]) return K93BookFormatHTML;
    if ([lower isEqualToString:@"docx"]) return K93BookFormatDOCX;
    if ([lower isEqualToString:@"m4b"] || [lower isEqualToString:@"audio"] || [lower isEqualToString:@"audiobook"]) return K93BookFormatM4B;
    if ([lower isEqualToString:@"mp3"]) return K93BookFormatMP3;
    return K93BookFormatUnknown;
}

NSString *K93FormatDurationSeconds(double seconds) {
    if (seconds < 0 || isnan(seconds) || isinf(seconds)) {
        seconds = 0;
    }
    NSInteger total = (NSInteger)llround(seconds);
    NSInteger hrs = total / 3600;
    NSInteger mins = (total % 3600) / 60;
    NSInteger secs = total % 60;
    if (hrs > 0) {
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hrs, (long)mins, (long)secs];
    }
    return [NSString stringWithFormat:@"%ld:%02ld", (long)mins, (long)secs];
}

NSString *K93FormatISODate(double epochSeconds) {
    time_t ts = (epochSeconds > 1.0 && !isnan(epochSeconds) && !isinf(epochSeconds))
        ? (time_t)llround(epochSeconds)
        : time(NULL);
    struct tm utc;
    memset(&utc, 0, sizeof(utc));
    gmtime_r(&ts, &utc);
    char buf[32];
    snprintf(buf, sizeof(buf), "%04d-%02d-%02d",
             utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday);
    return [NSString stringWithUTF8String:buf] ?: @"1970-01-01";
}

NSString *K93FormatISOTimestamp(double epochSeconds) {
    time_t ts = (epochSeconds > 1.0 && !isnan(epochSeconds) && !isinf(epochSeconds))
        ? (time_t)llround(epochSeconds)
        : time(NULL);
    struct tm utc;
    memset(&utc, 0, sizeof(utc));
    gmtime_r(&ts, &utc);
    char buf[40];
    snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02dZ",
             utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday,
             utc.tm_hour, utc.tm_min, utc.tm_sec);
    return [NSString stringWithUTF8String:buf] ?: @"1970-01-01T00:00:00Z";
}

@implementation K93Book

- (instancetype)init {
    self = [super init];
    if (self) {
        _playbackRate = 1.0;
        _seriesName = @"";
        _seriesIndex = 0.0;
        _readingStatus = K93ReadingStatusUnread;
        _tags = @"";
        _folderRelPath = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93Book *c = [[[self class] allocWithZone:zone] init];
    c.bookId = self.bookId;
    c.filePath = self.filePath;
    c.fileName = self.fileName;
    c.title = self.title;
    c.author = self.author;
    c.language = self.language;
    c.format = self.format;
    c.fileSize = self.fileSize;
    c.fileMtime = self.fileMtime;
    c.partialMD5 = self.partialMD5;
    c.coverCachePath = self.coverCachePath;
    c.totalPages = self.totalPages;
    c.currentPage = self.currentPage;
    c.currentChapter = self.currentChapter;
    c.charOffset = self.charOffset;
    c.progress = self.progress;
    c.durationSeconds = self.durationSeconds;
    c.lastPositionSeconds = self.lastPositionSeconds;
    c.playbackRate = self.playbackRate;
    c.lastOpened = self.lastOpened;
    c.addedAt = self.addedAt;
    c.seriesName = self.seriesName;
    c.seriesIndex = self.seriesIndex;
    c.readingStatus = self.readingStatus;
    c.tags = self.tags;
    c.folderRelPath = self.folderRelPath;
    return c;
}

- (BOOL)isAudiobook {
    return K93BookFormatIsAudiobook(self.format);
}

@end

@implementation K93Collection

- (instancetype)init {
    self = [super init];
    if (self) {
        _name = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93Collection *c = [[[self class] allocWithZone:zone] init];
    c.collectionId = self.collectionId;
    c.name = self.name;
    c.createdAt = self.createdAt;
    c.bookCount = self.bookCount;
    return c;
}

@end

@implementation K93CustomFontRecord

- (instancetype)init {
    self = [super init];
    if (self) {
        _familyName = @"";
        _styleName = @"";
        _postscriptName = @"";
        _filePath = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93CustomFontRecord *c = [[[self class] allocWithZone:zone] init];
    c.fontId = self.fontId;
    c.familyName = self.familyName;
    c.styleName = self.styleName;
    c.postscriptName = self.postscriptName;
    c.filePath = self.filePath;
    c.fileSize = self.fileSize;
    c.addedAt = self.addedAt;
    return c;
}

@end

@implementation K93LibraryFTSHit

- (instancetype)init {
    self = [super init];
    if (self) {
        _entityType = @"book";
        _snippet = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93LibraryFTSHit *c = [[[self class] allocWithZone:zone] init];
    c.entityType = self.entityType;
    c.bookId = self.bookId;
    c.snippet = self.snippet;
    return c;
}

@end

@implementation K93ActiveBookFTSHit

- (instancetype)init {
    self = [super init];
    if (self) {
        _snippet = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93ActiveBookFTSHit *c = [[[self class] allocWithZone:zone] init];
    c.chapterIndex = self.chapterIndex;
    c.snippet = self.snippet;
    return c;
}

@end

@implementation K93Bookmark

- (instancetype)init {
    self = [super init];
    if (self) {
        _timestampSeconds = -1.0;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93Bookmark *c = [[[self class] allocWithZone:zone] init];
    c.bookmarkId = self.bookmarkId;
    c.bookId = self.bookId;
    c.pageIndex = self.pageIndex;
    c.chapterIndex = self.chapterIndex;
    c.charOffset = self.charOffset;
    c.timestampSeconds = self.timestampSeconds;
    c.label = self.label;
    c.excerpt = self.excerpt;
    c.createdAt = self.createdAt;
    return c;
}

@end

@implementation K93AudioNote

- (instancetype)init {
    self = [super init];
    if (self) {
        _chapterTitle = @"";
        _note = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93AudioNote *c = [[[self class] allocWithZone:zone] init];
    c.noteId = self.noteId;
    c.bookId = self.bookId;
    c.timestampSeconds = self.timestampSeconds;
    c.chapterIndex = self.chapterIndex;
    c.chapterTitle = self.chapterTitle;
    c.note = self.note;
    c.createdAt = self.createdAt;
    return c;
}

@end

@implementation K93ExportableNote

- (instancetype)init {
    self = [super init];
    if (self) {
        _bookTitle = @"";
        _bookAuthor = @"";
        _bookFormat = @"";
        _quoteText = @"";
        _noteText = @"";
        _location = @"";
        _colorHex = @"";
        _timestampSeconds = -1.0;
        _createdISODate = @"";
        _createdISOTimestamp = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93ExportableNote *c = [[[self class] allocWithZone:zone] init];
    c.kind = self.kind;
    c.recordId = self.recordId;
    c.bookId = self.bookId;
    c.bookTitle = self.bookTitle;
    c.bookAuthor = self.bookAuthor;
    c.bookFormat = self.bookFormat;
    c.quoteText = self.quoteText;
    c.noteText = self.noteText;
    c.location = self.location;
    c.colorHex = self.colorHex;
    c.pageIndex = self.pageIndex;
    c.chapterIndex = self.chapterIndex;
    c.timestampSeconds = self.timestampSeconds;
    c.createdAt = self.createdAt;
    c.createdISODate = self.createdISODate;
    c.createdISOTimestamp = self.createdISOTimestamp;
    return c;
}

@end

@implementation K93Highlight

- (instancetype)init {
    self = [super init];
    if (self) {
        _colorHex = @"#FFE58F";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93Highlight *c = [[[self class] allocWithZone:zone] init];
    c.highlightId = self.highlightId;
    c.bookId = self.bookId;
    c.chapterIndex = self.chapterIndex;
    c.charOffset = self.charOffset;
    c.charLength = self.charLength;
    c.pageIndex = self.pageIndex;
    c.selectedText = self.selectedText;
    c.note = self.note;
    c.colorHex = self.colorHex;
    c.createdAt = self.createdAt;
    return c;
}

@end

@implementation K93BookSettings

+ (instancetype)defaultSettingsForBookId:(int64_t)bookId {
    K93BookSettings *s = [[K93BookSettings alloc] init];
    s.bookId = bookId;
    s.themeMode = K93ThemeModeDay;
    s.fontFamily = @"Literata";
    s.fontSize = 19.0;
    s.lineHeight = 1.45;
    s.marginHorizontal = 72.0;
    s.marginVertical = 36.0;
    s.textAlignment = K93TextAlignmentLeft;
    s.pdfCropMode = K93PDFCropModeAutoCrop;
    s.readingDirection = K93ReadingDirectionLTR;
    s.columnMode = K93ColumnModeAuto;
    s.twoPageSpread = NO;
    s.showFooter = YES;
    s.rememberPerBook = NO;
    s.oddCrop = @"";
    s.evenCrop = @"";
    s.articleFlow = K93ArticleFlowModeOff;
    s.zoomLock = NO;
    s.scanContrast = 1.0;
    s.scanWhiteClip = 255;
    s.inkBoldness = K93InkBoldnessOff;
    s.hyphenationEnabled = YES;
    s.overridePublisherStyles = NO;
    s.paragraphSpacing = 0.4;
    s.firstLineIndent = 0.0;
    s.pairedAudioBookId = 0;
    return s;
}

- (void)setPdfCropMode:(K93PDFCropMode)pdfCropMode {
    _pdfCropMode = pdfCropMode;
    _cropMode = (NSInteger)pdfCropMode;
}

- (void)setCropMode:(NSInteger)cropMode {
    _cropMode = cropMode;
    _pdfCropMode = (K93PDFCropMode)cropMode;
}

- (CGRect)oddCropRect {
    return K93CropRectFromString(_oddCrop);
}

- (void)setOddCropRect:(CGRect)oddCropRect {
    _oddCrop = [K93CropRectToString(oddCropRect) copy];
}

- (CGRect)evenCropRect {
    return K93CropRectFromString(_evenCrop);
}

- (void)setEvenCropRect:(CGRect)evenCropRect {
    _evenCrop = [K93CropRectToString(evenCropRect) copy];
}

- (id)copyWithZone:(NSZone *)zone {
    K93BookSettings *c = [[[self class] allocWithZone:zone] init];
    c.bookId = self.bookId;
    c.themeMode = self.themeMode;
    c.fontFamily = self.fontFamily;
    c.fontSize = self.fontSize;
    c.lineHeight = self.lineHeight;
    c.marginHorizontal = self.marginHorizontal;
    c.marginVertical = self.marginVertical;
    c.textAlignment = self.textAlignment;
    c.pdfCropMode = self.pdfCropMode;
    c.readingDirection = self.readingDirection;
    c.columnMode = self.columnMode;
    c.twoPageSpread = self.twoPageSpread;
    c.showFooter = self.showFooter;
    c.rememberPerBook = self.rememberPerBook;
    c.oddCrop = self.oddCrop;
    c.evenCrop = self.evenCrop;
    c.articleFlow = self.articleFlow;
    c.zoomLock = self.zoomLock;
    c.scanContrast = self.scanContrast;
    c.scanWhiteClip = self.scanWhiteClip;
    c.inkBoldness = self.inkBoldness;
    c.hyphenationEnabled = self.hyphenationEnabled;
    c.overridePublisherStyles = self.overridePublisherStyles;
    c.paragraphSpacing = self.paragraphSpacing;
    c.firstLineIndent = self.firstLineIndent;
    c.pairedAudioBookId = self.pairedAudioBookId;
    return c;
}

@end

@implementation K93CustomOPDSFeed

- (instancetype)init {
    self = [super init];
    if (self) {
        _title = @"";
        _url = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93CustomOPDSFeed *c = [[[self class] allocWithZone:zone] init];
    c.feedId = self.feedId;
    c.title = self.title;
    c.url = self.url;
    c.addedAt = self.addedAt;
    return c;
}

@end

@implementation K93DailyReadingBucket

- (instancetype)init {
    self = [super init];
    if (self) {
        _dateISO = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93DailyReadingBucket *c = [[[self class] allocWithZone:zone] init];
    c.dateISO = self.dateISO;
    c.minutes = self.minutes;
    c.totalSeconds = self.totalSeconds;
    c.pages = self.pages;
    return c;
}

- (NSDictionary *)toJSONDictionary {
    return @{
        @"date": self.dateISO ?: @"",
        @"minutes": @(round(self.minutes * 10.0) / 10.0),
        @"pages": @(self.pages)
    };
}

@end

@implementation K93TopBookReadingStat

- (instancetype)init {
    self = [super init];
    if (self) {
        _title = @"";
        _author = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93TopBookReadingStat *c = [[[self class] allocWithZone:zone] init];
    c.bookId = self.bookId;
    c.title = self.title;
    c.author = self.author;
    c.minutes = self.minutes;
    c.totalSeconds = self.totalSeconds;
    c.pages = self.pages;
    return c;
}

- (NSDictionary *)toJSONDictionary {
    return @{
        @"bookId": @(self.bookId),
        @"title": self.title ?: @"",
        @"author": self.author ?: @"",
        @"minutes": @(round(self.minutes * 10.0) / 10.0),
        @"pages": @(self.pages)
    };
}

@end

@implementation K93ReadingStatsSummary

- (instancetype)init {
    self = [super init];
    if (self) {
        _dailyBuckets = @[];
        _topBooks = @[];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93ReadingStatsSummary *c = [[[self class] allocWithZone:zone] init];
    c.todayMinutes = self.todayMinutes;
    c.last7DaysMinutes = self.last7DaysMinutes;
    c.totalMinutes = self.totalMinutes;
    c.todaySeconds = self.todaySeconds;
    c.last7DaysSeconds = self.last7DaysSeconds;
    c.totalSeconds = self.totalSeconds;
    c.currentStreakDays = self.currentStreakDays;
    c.longestStreakDays = self.longestStreakDays;
    c.booksFinished = self.booksFinished;
    c.dailyBuckets = self.dailyBuckets;
    c.topBooks = self.topBooks;
    return c;
}

- (NSDictionary *)toJSONDictionary {
    NSMutableArray *dailyArr = [NSMutableArray arrayWithCapacity:self.dailyBuckets.count];
    for (K93DailyReadingBucket *b in self.dailyBuckets) {
        [dailyArr addObject:[b toJSONDictionary]];
    }
    NSMutableArray *topArr = [NSMutableArray arrayWithCapacity:self.topBooks.count];
    for (K93TopBookReadingStat *tb in self.topBooks) {
        [topArr addObject:[tb toJSONDictionary]];
    }
    return @{
        @"todayMinutes": @(round(self.todayMinutes * 10.0) / 10.0),
        @"last7DaysMinutes": @(round(self.last7DaysMinutes * 10.0) / 10.0),
        @"totalMinutes": @(round(self.totalMinutes * 10.0) / 10.0),
        @"currentStreakDays": @(self.currentStreakDays),
        @"longestStreakDays": @(self.longestStreakDays),
        @"booksFinished": @(self.booksFinished),
        @"daily": dailyArr,
        @"topBooks": topArr
    };
}

@end

@implementation K93TOCItem

- (instancetype)init {
    self = [super init];
    if (self) {
        _chapterIndex = -1;
        _pageIndex = -1;
        _level = 0;
        _children = @[];
    }
    return self;
}

@end

@implementation K93SearchResult
@end

@implementation K93ChapterCacheEntry

- (instancetype)init {
    self = [super init];
    if (self) {
        _fontKey = @"";
        _viewportKey = @"";
        _chapterPageCounts = @[];
        _tocJSON = @"[]";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93ChapterCacheEntry *c = [[[self class] allocWithZone:zone] init];
    c.bookId = self.bookId;
    c.fileMtime = self.fileMtime;
    c.fileSize = self.fileSize;
    c.fontKey = self.fontKey;
    c.viewportKey = self.viewportKey;
    c.chapterPageCounts = self.chapterPageCounts;
    c.totalPages = self.totalPages;
    c.tocJSON = self.tocJSON;
    c.updatedAt = self.updatedAt;
    return c;
}

@end

@implementation K93CacheStats
@end

@implementation K93InlineSpan
@end

@implementation K93TextBlock

- (instancetype)init {
    self = [super init];
    if (self) {
        _text = @"";
        _spans = @[];
    }
    return self;
}

@end

@implementation K93TextChapter

- (instancetype)init {
    self = [super init];
    if (self) {
        _title = @"";
        _href = @"";
        _blocks = @[];
        _isLoaded = YES;
        _estimatedCharCount = 0;
    }
    return self;
}

- (NSString *)plainText {
    NSMutableString *buf = [NSMutableString string];
    for (K93TextBlock *block in self.blocks) {
        if (block.text.length > 0) {
            if (buf.length > 0) {
                [buf appendString:@"\n\n"];
            }
            [buf appendString:block.text];
        }
    }
    return buf;
}

@end

@implementation K93TextDocument

- (instancetype)init {
    self = [super init];
    if (self) {
        _title = @"";
        _author = @"";
        _language = @"";
        _seriesName = @"";
        _seriesIndex = 0.0;
        _chapters = @[];
        _tableOfContents = @[];
    }
    return self;
}

- (NSData *)resourceDataForHref:(NSString *)href {
    if (href.length == 0 || self.resourceLoader == nil) {
        return nil;
    }
    return self.resourceLoader(href);
}

- (K93TextChapter *)ensureChapterLoaded:(NSInteger)chapterIndex {
    NSArray<K93TextChapter *> *chs = self.chapters;
    if (chapterIndex < 0 || (NSUInteger)chapterIndex >= chs.count) {
        return nil;
    }
    K93TextChapter *ch = chs[(NSUInteger)chapterIndex];
    if (ch.isLoaded) {
        return ch;
    }
    K93ChapterBlocksLoaderBlock loader = self.chapterLoader;
    if (loader == nil) {
        ch.isLoaded = YES;
        return ch;
    }
    @synchronized(self) {
        if (!ch.isLoaded) {
            NSArray<K93TextBlock *> *loaded = loader(chapterIndex);
            ch.blocks = loaded ?: @[];
            ch.isLoaded = YES;
        }
    }
    return ch;
}

static NSDictionary *K93TOCToDict(K93TOCItem *item) {
    NSMutableArray *childDicts = [NSMutableArray arrayWithCapacity:item.children.count];
    for (K93TOCItem *c in item.children) {
        [childDicts addObject:K93TOCToDict(c)];
    }
    return @{
        @"t": item.title ?: @"",
        @"h": item.href ?: @"",
        @"c": @(item.chapterIndex),
        @"p": @(item.pageIndex),
        @"l": @(item.level),
        @"k": childDicts
    };
}

static K93TOCItem *K93TOCFromDict(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    K93TOCItem *item = [[K93TOCItem alloc] init];
    item.title = [d[@"t"] isKindOfClass:[NSString class]] ? d[@"t"] : @"";
    item.href = [d[@"h"] isKindOfClass:[NSString class]] ? d[@"h"] : @"";
    id rawC = d[@"c"];
    id rawP = d[@"p"];
    id rawL = d[@"l"];
    item.chapterIndex = ([rawC isKindOfClass:[NSNumber class]] || [rawC isKindOfClass:[NSString class]]) ? [rawC integerValue] : 0;
    item.pageIndex = ([rawP isKindOfClass:[NSNumber class]] || [rawP isKindOfClass:[NSString class]]) ? [rawP integerValue] : -1;
    item.level = ([rawL isKindOfClass:[NSNumber class]] || [rawL isKindOfClass:[NSString class]]) ? [rawL integerValue] : 0;
    NSArray *kids = [d[@"k"] isKindOfClass:[NSArray class]] ? d[@"k"] : nil;
    if (kids.count > 0) {
        NSMutableArray<K93TOCItem *> *arr = [NSMutableArray arrayWithCapacity:kids.count];
        for (id k in kids) {
            K93TOCItem *child = K93TOCFromDict(k);
            if (child) [arr addObject:child];
        }
        item.children = arr;
    }
    return item;
}

+ (NSString *)serializeTOCToJSON:(NSArray<K93TOCItem *> *)toc {
    if (toc.count == 0) return @"[]";
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:toc.count];
    for (K93TOCItem *item in toc) {
        [arr addObject:K93TOCToDict(item)];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
    if (data.length == 0) return @"[]";
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"[]";
}

+ (NSArray<K93TOCItem *> *)deserializeTOCFromJSON:(NSString *)json {
    if (json.length == 0) return @[];
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length == 0) return @[];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<K93TOCItem *> *out = [NSMutableArray arrayWithCapacity:[(NSArray *)obj count]];
    for (id d in (NSArray *)obj) {
        K93TOCItem *item = K93TOCFromDict(d);
        if (item) [out addObject:item];
    }
    return out;
}

@end
