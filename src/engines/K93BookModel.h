#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

typedef NS_ENUM(NSInteger, K93BookFormat) {
    K93BookFormatUnknown = 0,
    K93BookFormatEPUB    = 1,
    K93BookFormatPDF     = 2,
    K93BookFormatCBZ     = 3,
    K93BookFormatMD      = 4,
    K93BookFormatTXT     = 5,
    K93BookFormatDjVu    = 6,
    K93BookFormatFB2     = 7,
    K93BookFormatMOBI    = 8,
    K93BookFormatRTF     = 9,
    K93BookFormatHTML    = 10,
    K93BookFormatDOCX    = 11,
    K93BookFormatM4B     = 12,
    K93BookFormatMP3     = 13
};

typedef NS_ENUM(NSInteger, K93ThemeMode) {
    K93ThemeModeDay       = 0,
    K93ThemeModeSepia     = 1,
    K93ThemeModeEInk      = 2,
    K93ThemeModeNight     = 3,
    K93ThemeModeWarmNight = 4
};

typedef NS_ENUM(NSInteger, K93ColumnMode) {
    K93ColumnModeAuto = 0,
    K93ColumnModeOne  = 1,
    K93ColumnModeTwo  = 2
};

typedef NS_ENUM(NSInteger, K93ReadingDirection) {
    K93ReadingDirectionLTR = 0,
    K93ReadingDirectionRTL = 1
};

typedef NS_ENUM(NSInteger, K93PDFCropMode) {
    K93PDFCropModeNone            = 0,
    K93PDFCropModeFitWidth        = 1,
    K93PDFCropModeFitPage         = 2,
    K93PDFCropModeAutoCrop        = 3,
    K93PDFCropModeAutoCropOddEven = 4,
    K93PDFCropModeManual          = 5,
    K93PDFCropModeManualOddEven   = 6
};

typedef NS_ENUM(NSInteger, K93ReadingStatus) {
    K93ReadingStatusUnread   = 0,
    K93ReadingStatusReading  = 1,
    K93ReadingStatusFinished = 2
};

typedef NS_ENUM(NSInteger, K93MediaScope) {
    K93MediaScopeAll       = 0,
    K93MediaScopeBooks     = 1,
    K93MediaScopeDocuments = 2,
    K93MediaScopeComics    = 3,
    K93MediaScopeAudio     = 4
};

typedef NS_ENUM(NSInteger, K93ArticleFlowMode) {
    K93ArticleFlowModeOff       = 0,
    K93ArticleFlowModeTwoColumn = 1,
    K93ArticleFlowModeQuadrant  = 2
};

typedef NS_ENUM(NSInteger, K93InkBoldnessMode) {
    K93InkBoldnessOff    = 0,
    K93InkBoldnessLight  = 1,
    K93InkBoldnessStrong = 2
};

typedef NS_ENUM(NSInteger, K93SortOrder) {
    K93SortOrderRecent = 0,
    K93SortOrderTitle  = 1,
    K93SortOrderAuthor = 2,
    K93SortOrderFormat = 3,
    K93SortOrderSize   = 4
};

typedef NS_ENUM(NSInteger, K93TextAlignment) {
    K93TextAlignmentLeft      = 0,
    K93TextAlignmentJustified = 1
};

FOUNDATION_EXPORT K93BookFormat K93BookFormatFromPath(NSString *path);
FOUNDATION_EXPORT NSString *K93BookFormatBadgeTitle(K93BookFormat format);
FOUNDATION_EXPORT NSString *K93BookFormatCategoryBadgeTitle(K93BookFormat format);
FOUNDATION_EXPORT NSString *K93BookFormatString(K93BookFormat format);
FOUNDATION_EXPORT K93BookFormat K93BookFormatFromString(NSString *str);
FOUNDATION_EXPORT BOOL K93BookFormatIsAudiobook(K93BookFormat format);
FOUNDATION_EXPORT K93MediaScope K93MediaScopeForBookFormat(K93BookFormat format);
FOUNDATION_EXPORT NSString *K93CropRectToString(CGRect rect);
FOUNDATION_EXPORT CGRect K93CropRectFromString(NSString *str);
FOUNDATION_EXPORT NSString *K93FormatDurationSeconds(double seconds);
FOUNDATION_EXPORT NSString *K93FormatISODate(double epochSeconds);
FOUNDATION_EXPORT NSString *K93FormatISOTimestamp(double epochSeconds);

#pragma mark - Library & Persistence Models

@interface K93Book : NSObject <NSCopying>
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *language;
@property (nonatomic, assign) K93BookFormat format;
@property (nonatomic, assign) int64_t fileSize;
@property (nonatomic, assign) double fileMtime;
@property (nonatomic, copy) NSString *partialMD5;
@property (nonatomic, copy) NSString *coverCachePath;
@property (nonatomic, assign) NSInteger totalPages;
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, assign) NSInteger currentChapter;
@property (nonatomic, assign) NSInteger charOffset;
@property (nonatomic, assign) double progress; /* 0.0 .. 1.0 */
@property (nonatomic, assign) double durationSeconds;     /* Audiobook total duration in seconds */
@property (nonatomic, assign) double lastPositionSeconds; /* Audiobook playback position in seconds */
@property (nonatomic, assign) double playbackRate;        /* Audiobook per-book playback rate (0.75..2.0, default 1.0) */
@property (nonatomic, assign) double lastOpened;
@property (nonatomic, assign) double addedAt;
@property (nonatomic, copy) NSString *seriesName;             /* empty if standalone */
@property (nonatomic, assign) double seriesIndex;             /* 0.0 if unset, else e.g. 1.0, 2.5 */
@property (nonatomic, assign) K93ReadingStatus readingStatus; /* 0=unread, 1=reading, 2=finished */
@property (nonatomic, copy) NSString *tags;                   /* comma-separated tags */
@property (nonatomic, copy) NSString *folderRelPath;          /* relative subfolder path inside K93Reader/ */
@property (nonatomic, assign, readonly) BOOL isAudiobook;
@end

@interface K93Collection : NSObject <NSCopying>
@property (nonatomic, assign) int64_t collectionId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) double createdAt;
@property (nonatomic, assign) NSInteger bookCount;
@end

@interface K93CustomFontRecord : NSObject <NSCopying>
@property (nonatomic, assign) int64_t fontId;
@property (nonatomic, copy) NSString *familyName;
@property (nonatomic, copy) NSString *styleName;
@property (nonatomic, copy) NSString *postscriptName;
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, assign) int64_t fileSize;
@property (nonatomic, assign) double addedAt;
@end

@interface K93LibraryFTSHit : NSObject <NSCopying>
@property (nonatomic, copy) NSString *entityType; /* "book", "highlight", "note", "audio_note" */
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, copy) NSString *snippet;
@end

@interface K93ActiveBookFTSHit : NSObject <NSCopying>
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, copy) NSString *snippet;
@end

@interface K93Bookmark : NSObject <NSCopying>
@property (nonatomic, assign) int64_t bookmarkId;
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, assign) NSInteger charOffset;
@property (nonatomic, assign) double timestampSeconds; /* >= 0.0 for audiobook bookmarks; -1.0 for text bookmarks */
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *excerpt;
@property (nonatomic, assign) double createdAt;
@end

@interface K93AudioNote : NSObject <NSCopying>
@property (nonatomic, assign) int64_t noteId;
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, assign) double timestampSeconds;
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, copy) NSString *chapterTitle;
@property (nonatomic, copy) NSString *note;
@property (nonatomic, assign) double createdAt;
@end

typedef NS_ENUM(NSInteger, K93ExportableNoteKind) {
    K93ExportableNoteKindHighlight = 0,
    K93ExportableNoteKindAudioNote = 1
};

@interface K93ExportableNote : NSObject <NSCopying>
@property (nonatomic, assign) K93ExportableNoteKind kind;
@property (nonatomic, assign) int64_t recordId;
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, copy) NSString *bookTitle;
@property (nonatomic, copy) NSString *bookAuthor;
@property (nonatomic, copy) NSString *bookFormat;
@property (nonatomic, copy) NSString *quoteText;
@property (nonatomic, copy) NSString *noteText;
@property (nonatomic, copy) NSString *location;
@property (nonatomic, copy) NSString *colorHex;
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, assign) double timestampSeconds; /* >= 0.0 for audio notes; -1.0 for text highlights */
@property (nonatomic, assign) double createdAt;
@property (nonatomic, copy) NSString *createdISODate;      /* YYYY-MM-DD (UTC) */
@property (nonatomic, copy) NSString *createdISOTimestamp; /* YYYY-MM-DDTHH:MM:SSZ (UTC) */
@end

@interface K93Highlight : NSObject <NSCopying>
@property (nonatomic, assign) int64_t highlightId;
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, assign) NSInteger charOffset;
@property (nonatomic, assign) NSInteger charLength;
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, copy) NSString *selectedText;
@property (nonatomic, copy) NSString *note;
@property (nonatomic, copy) NSString *colorHex; /* e.g. @"#FFE58F" */
@property (nonatomic, assign) double createdAt;
@end

@interface K93BookSettings : NSObject <NSCopying>
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, assign) K93ThemeMode themeMode;
@property (nonatomic, copy) NSString *fontFamily;
@property (nonatomic, assign) CGFloat fontSize;         /* 12.0 .. 34.0 */
@property (nonatomic, assign) CGFloat lineHeight;       /* 1.1 .. 1.8 */
@property (nonatomic, assign) CGFloat marginHorizontal; /* points */
@property (nonatomic, assign) CGFloat marginVertical;   /* points */
@property (nonatomic, assign) K93TextAlignment textAlignment;
@property (nonatomic, assign) K93PDFCropMode pdfCropMode;
@property (nonatomic, assign) K93ReadingDirection readingDirection;
@property (nonatomic, assign) K93ColumnMode columnMode;
@property (nonatomic, assign) BOOL twoPageSpread;
@property (nonatomic, assign) BOOL showFooter;
@property (nonatomic, assign) BOOL rememberPerBook;

/* PDF / DjVu Study Settings (Schema v5) */
@property (nonatomic, assign) NSInteger cropMode;             /* synchronized with pdfCropMode */
@property (nonatomic, copy) NSString *oddCrop;                /* normalized "x,y,w,h" or empty */
@property (nonatomic, copy) NSString *evenCrop;               /* normalized "x,y,w,h" or empty */
@property (nonatomic, assign) CGRect oddCropRect;             /* parsed/serialized mirror of oddCrop */
@property (nonatomic, assign) CGRect evenCropRect;            /* parsed/serialized mirror of evenCrop */
@property (nonatomic, assign) K93ArticleFlowMode articleFlow; /* 0=Off, 1=TwoColumn, 2=Quadrant */
@property (nonatomic, assign) BOOL zoomLock;                  /* lock horizontal swipe while zoomed */
@property (nonatomic, assign) CGFloat scanContrast;           /* 1.0 .. 2.0 (default 1.0) */
@property (nonatomic, assign) NSInteger scanWhiteClip;        /* 200 .. 255 (default 255 = off) */
@property (nonatomic, assign) K93InkBoldnessMode inkBoldness; /* 0=Off, 1=Light, 2=Strong */

/* Typography, Hyphenation & Audiobook Pairing (Schema v6) */
@property (nonatomic, assign) BOOL hyphenationEnabled;       /* default YES */
@property (nonatomic, assign) BOOL overridePublisherStyles;  /* default NO */
@property (nonatomic, assign) CGFloat paragraphSpacing;      /* 0.0 .. 1.2 em (default 0.4) */
@property (nonatomic, assign) CGFloat firstLineIndent;       /* 0.0 / 16.0 / 24.0 pt (default 0.0) */
@property (nonatomic, assign) int64_t pairedAudioBookId;     /* 0 = none */

+ (instancetype)defaultSettingsForBookId:(int64_t)bookId;
@end

#pragma mark - Custom OPDS & Reading Telemetry Models (Schema v6)

@interface K93CustomOPDSFeed : NSObject <NSCopying>
@property (nonatomic, assign) int64_t feedId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, assign) int64_t addedAt;
@end

@interface K93DailyReadingBucket : NSObject <NSCopying>
@property (nonatomic, copy) NSString *dateISO; /* YYYY-MM-DD (UTC) */
@property (nonatomic, assign) double minutes;
@property (nonatomic, assign) NSInteger totalSeconds;
@property (nonatomic, assign) NSInteger pages;
- (NSDictionary *)toJSONDictionary;
@end

@interface K93TopBookReadingStat : NSObject <NSCopying>
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, assign) double minutes;
@property (nonatomic, assign) NSInteger totalSeconds;
@property (nonatomic, assign) NSInteger pages;
- (NSDictionary *)toJSONDictionary;
@end

@interface K93ReadingStatsSummary : NSObject <NSCopying>
@property (nonatomic, assign) double todayMinutes;
@property (nonatomic, assign) double last7DaysMinutes;
@property (nonatomic, assign) double totalMinutes;
@property (nonatomic, assign) NSInteger todaySeconds;
@property (nonatomic, assign) NSInteger last7DaysSeconds;
@property (nonatomic, assign) int64_t totalSeconds;
@property (nonatomic, assign) NSInteger currentStreakDays;
@property (nonatomic, assign) NSInteger longestStreakDays;
@property (nonatomic, assign) NSInteger booksFinished;
@property (nonatomic, copy) NSArray<K93DailyReadingBucket *> *dailyBuckets; /* up to 90 entries, ASC */
@property (nonatomic, copy) NSArray<K93TopBookReadingStat *> *topBooks;     /* up to 8 entries, DESC */
- (NSDictionary *)toJSONDictionary;
@end

@interface K93TOCItem : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *href;
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, assign) NSInteger pageIndex; /* 0-based for PDF, or -1 if chapter-based */
@property (nonatomic, assign) NSInteger level;
@property (nonatomic, copy) NSArray<K93TOCItem *> *children;
@end

@interface K93SearchResult : NSObject
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, assign) NSInteger charOffset;
@property (nonatomic, assign) NSInteger matchLength;
@property (nonatomic, copy) NSString *snippet;
@property (nonatomic, copy) NSString *chapterTitle;
@end

#pragma mark - Pagination & Diagnostics Cache Models (v0.3.0)

@interface K93ChapterCacheEntry : NSObject <NSCopying>
@property (nonatomic, assign) int64_t bookId;
@property (nonatomic, assign) double fileMtime;
@property (nonatomic, assign) int64_t fileSize;
@property (nonatomic, copy) NSString *fontKey;
@property (nonatomic, copy) NSString *viewportKey;
@property (nonatomic, copy) NSArray<NSNumber *> *chapterPageCounts; /* NSInteger page count per chapter */
@property (nonatomic, assign) NSInteger totalPages;
@property (nonatomic, copy) NSString *tocJSON;
@property (nonatomic, assign) double updatedAt;
@end

@interface K93CacheStats : NSObject
@property (nonatomic, assign) NSInteger bookCount;
@property (nonatomic, assign) int64_t libraryTotalBytes;
@property (nonatomic, assign) NSInteger coverDiskFileCount;
@property (nonatomic, assign) int64_t coverDiskBytes;
@property (nonatomic, assign) NSInteger chapterCacheEntryCount;
@end

#pragma mark - Structured Reflowable Document Models (EPUB / MD / TXT)

typedef NS_ENUM(NSInteger, K93TextBlockType) {
    K93TextBlockParagraph = 0,
    K93TextBlockHeading1,
    K93TextBlockHeading2,
    K93TextBlockHeading3,
    K93TextBlockHeading4,
    K93TextBlockHeading5,
    K93TextBlockHeading6,
    K93TextBlockBlockquote,
    K93TextBlockListItem,
    K93TextBlockCodeBlock,
    K93TextBlockHorizontalRule,
    K93TextBlockImage
};

typedef NS_OPTIONS(NSUInteger, K93InlineStyleMask) {
    K93InlineStyleNone      = 0,
    K93InlineStyleBold      = 1 << 0,
    K93InlineStyleItalic    = 1 << 1,
    K93InlineStyleCode      = 1 << 2,
    K93InlineStyleUnderline = 1 << 3
};

@interface K93InlineSpan : NSObject
@property (nonatomic, assign) NSRange range;
@property (nonatomic, assign) K93InlineStyleMask style;
@property (nonatomic, copy) NSString *linkHref;
@end

@interface K93TextBlock : NSObject
@property (nonatomic, assign) K93TextBlockType type;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSArray<K93InlineSpan *> *spans;
@property (nonatomic, copy) NSString *imageHref;
@property (nonatomic, copy) NSString *imageAlt;
@property (nonatomic, assign) NSInteger listOrdinal; /* 0 = unordered bullet, >0 = ordered index */
@end

@interface K93TextChapter : NSObject
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *href;
@property (nonatomic, copy) NSArray<K93TextBlock *> *blocks;
@property (nonatomic, assign) BOOL isLoaded; /* YES once blocks are materialized (default YES) */
@property (nonatomic, assign) NSUInteger estimatedCharCount;
- (NSString *)plainText;
@end

typedef NSData *(^K93ResourceLoaderBlock)(NSString *href);
typedef NSArray<K93TextBlock *> *(^K93ChapterBlocksLoaderBlock)(NSInteger chapterIndex);
typedef void (^K93DocumentCompletionProgressBlock)(NSArray<K93TextChapter *> *chapters,
                                                   NSArray<K93TOCItem *> *toc,
                                                   BOOL finished);
typedef void (^K93DocumentBackgroundCompleteBlock)(BOOL (^shouldCancel)(void),
                                                   K93DocumentCompletionProgressBlock progress);

@interface K93TextDocument : NSObject
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *language;
@property (nonatomic, copy) NSString *seriesName;
@property (nonatomic, assign) double seriesIndex;
@property (nonatomic, copy) NSString *coverImageHref;
@property (nonatomic, strong) NSData *coverImageData;
@property (nonatomic, copy) NSArray<K93TextChapter *> *chapters;
@property (nonatomic, copy) NSArray<K93TOCItem *> *tableOfContents;
@property (nonatomic, copy) K93ResourceLoaderBlock resourceLoader;
@property (nonatomic, copy) K93ChapterBlocksLoaderBlock chapterLoader;
@property (nonatomic, assign) BOOL isPartialDocument;
@property (nonatomic, copy) K93DocumentBackgroundCompleteBlock backgroundCompleteLoader;

/* Lazily loads embedded resource bytes (e.g., EPUB inline images from ZIP). */
- (NSData *)resourceDataForHref:(NSString *)href;

/* Materializes blocks for chapterIndex via chapterLoader if !chapter.isLoaded. Thread-safe. */
- (K93TextChapter *)ensureChapterLoaded:(NSInteger)chapterIndex;

/* JSON serialization helpers for SQLite v2 chapter_cache TOC persistence. */
+ (NSString *)serializeTOCToJSON:(NSArray<K93TOCItem *> *)toc;
+ (NSArray<K93TOCItem *> *)deserializeTOCFromJSON:(NSString *)json;
@end
