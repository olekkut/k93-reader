#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import "K93BookModel.h"

@class K93Database;

@interface K93TextLayoutConfig : NSObject <NSCopying>
@property (nonatomic, copy) NSString *fontFamily;
@property (nonatomic, assign) CGFloat fontSize;
@property (nonatomic, assign) CGFloat lineHeight;
@property (nonatomic, assign) CGFloat marginHorizontal;
@property (nonatomic, assign) CGFloat marginVertical;
@property (nonatomic, assign) K93TextAlignment alignment;
@property (nonatomic, assign) K93ColumnMode columnMode;
@property (nonatomic, assign) K93ThemeMode themeMode;
@property (nonatomic, assign) BOOL hyphenationEnabled;
@property (nonatomic, assign) BOOL overridePublisherStyles;
@property (nonatomic, assign) CGFloat paragraphSpacing;  /* 0.0 .. 1.2 em */
@property (nonatomic, assign) CGFloat firstLineIndent;   /* 0.0 / 16.0 / 24.0 pt */
@property (nonatomic, assign, readonly) BOOL isLightTheme;
@property (nonatomic, assign) CGSize viewportSize;
@property (nonatomic, strong) UIColor *textColor;
@property (nonatomic, strong) UIColor *backgroundColor;
@property (nonatomic, strong) UIColor *accentColor;
@property (nonatomic, strong) UIColor *codeBackgroundColor;
@property (nonatomic, strong) UIColor *mutedTextColor;

+ (instancetype)configFromSettings:(K93BookSettings *)settings viewportSize:(CGSize)viewportSize;
+ (NSArray<NSString *> *)availableFontFamilies;

- (BOOL)isLandscapeViewport;
- (NSInteger)resolvedColumnCount;
- (CGFloat)snappedLineHeight;

/* Deterministic cache keys for SQLite chapter_cache (theme colors excluded so theme switch is instant).
 * viewportCacheKey encodes WxH, orientation (portrait/landscape), and resolved columnCount (1col/2col)
 * so Portrait 1-column and Landscape 2-column caches coexist cleanly without invalidation. */
- (NSString *)fontCacheKey;
- (NSString *)viewportCacheKey;
@end

@interface K93PageSlice : NSObject
@property (nonatomic, assign) NSInteger globalPageIndex;
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, assign) NSInteger pageIndexInChapter;
@property (nonatomic, assign) NSRange attributedRange;   /* UTF-16 range inside chapter attributedString */
@property (nonatomic, assign) NSInteger columnCount;     /* 1 or 2 */
@property (nonatomic, assign) NSRange leftColumnRange;   /* UTF-16 range in chapter attributedString */
@property (nonatomic, assign) NSRange rightColumnRange;  /* UTF-16 range in chapter attributedString (len 0 in 1-col) */
@property (nonatomic, assign) NSInteger globalCharOffset; /* cumulative UTF-16 char offset across document */
@property (nonatomic, assign) NSInteger globalCharLength;
@property (nonatomic, copy) NSString *chapterTitle;
@end

typedef void (^K93PaginatorProgressBlock)(NSInteger totalPageCount,
                                          NSInteger paginatedChapters,
                                          NSInteger totalChapters,
                                          BOOL finished);

/*
 * Native CoreText (CTFramesetter) paginator & renderer for EPUB, FB2, MOBI, RTF,
 * HTML, DOCX, Markdown, and TXT.
 * v0.3.0 supports instant-open lazy chapter-first pagination, SQLite v2 chapter_cache,
 * cancellable background pagination via generation tokens, bounded attributed-string
 * NSCache, dynamic reflow with charOffset preservation, inline images, highlights, and search.
 */
@interface K93CoreTextPaginator : NSObject

@property (nonatomic, readonly, strong) K93TextDocument *document;
@property (nonatomic, readonly, strong) K93TextLayoutConfig *layoutConfig;
@property (nonatomic, readonly) NSInteger totalPageCount;
@property (nonatomic, readonly) NSInteger totalCharacterCount;
@property (nonatomic, readonly) BOOL isPaginationComplete;
@property (nonatomic, readonly) NSInteger paginatedChapterCount;
@property (nonatomic, readonly) BOOL usedChapterCache;
@property (nonatomic, readonly) NSInteger activeColumnCount;

- (instancetype)initWithDocument:(K93TextDocument *)document;

/* Optional: bind book metadata & DB so paginator reads/writes SQLite v2 chapter_cache. */
- (void)attachBook:(K93Book *)book database:(K93Database *)database;

/* Rebuilds attributed strings and page slices synchronously for all chapters (v0.2.0 compatible). */
- (void)paginateWithConfig:(K93TextLayoutConfig *)config;

/*
 * Fast lazy pagination (v0.3.0):
 * Cancels any prior background pagination, consults SQLite v2 chapter_cache (if attached),
 * paginates ONLY targetChapter synchronously so Page 1 is immediately renderable, and
 * optionally launches low-priority serial background pagination for remaining chapters
 * (calling progressBlock on main queue and saving chapter_cache on completion).
 */
- (void)paginateConfig:(K93TextLayoutConfig *)config
         targetChapter:(NSInteger)targetChapter
    startBackgroundAll:(BOOL)startBackgroundAll
         progressBlock:(K93PaginatorProgressBlock)progressBlock;

/* Instant theme-only color switch without repaginating when font/margins/viewport are unchanged. */
- (void)updateThemeConfig:(K93TextLayoutConfig *)config;

/* Cancels any in-flight background pagination / streaming document completion. */
- (void)cancelBackgroundPagination;

/* Unified lazy document loader dispatching to the format-specific targetChapter parser. */
+ (K93TextDocument *)loadDocumentAtPath:(NSString *)filePath
                                 format:(K93BookFormat)format
                          targetChapter:(NSInteger)targetChapter
                                  error:(NSError **)error;

/* Synchronous cold/warm single-chapter open (ideal for --self-test latency benchmarks). */
+ (instancetype)openBookSyncForTargetChapter:(K93Book *)book
                                    database:(K93Database *)database
                                      config:(K93TextLayoutConfig *)config
                               targetChapter:(NSInteger)targetChapter
                          startBackgroundAll:(BOOL)startBackgroundAll
                                       error:(NSError **)error;

/* Async non-blocking open: parses + paginates ONLY targetChapter on a high-priority GCD queue,
 * delivers paginator to readyBlock on main queue so Page 1 renders immediately, then completes
 * remaining chapters on a low-priority serial queue (reporting to progressBlock on main queue).
 */
+ (void)openBookAsync:(K93Book *)book
             database:(K93Database *)database
               config:(K93TextLayoutConfig *)config
        targetChapter:(NSInteger)targetChapter
           readyBlock:(void (^)(K93CoreTextPaginator *paginator, NSError *error))readyBlock
        progressBlock:(K93PaginatorProgressBlock)progressBlock;

- (K93PageSlice *)pageSliceAtIndex:(NSInteger)globalPageIndex;
- (NSInteger)firstGlobalPageIndexForChapter:(NSInteger)chapterIndex;
- (NSInteger)globalPageIndexForChapter:(NSInteger)chapterIndex pageInChapter:(NSInteger)pageInChapter;
- (NSInteger)pageCountForChapter:(NSInteger)chapterIndex;
- (NSInteger)globalPageIndexForChapter:(NSInteger)chapterIndex charOffsetInChapter:(NSInteger)offset;
- (NSInteger)globalPageIndexForGlobalCharOffset:(NSInteger)globalCharOffset;
- (NSInteger)globalCharOffsetForPageIndex:(NSInteger)globalPageIndex;

- (NSAttributedString *)attributedStringForChapter:(NSInteger)chapterIndex;
- (NSString *)excerptForPageIndex:(NSInteger)globalPageIndex maxLength:(NSInteger)maxLength;

/* Column geometry helpers (UIKit top-left coordinates) & Level-1 TOC footer ticks (v0.5.0). */
- (void)columnRectsForBounds:(CGRect)bounds
                 outLeftRect:(CGRect *)outLeft
                outRightRect:(CGRect *)outRight
              outColumnCount:(NSInteger *)outCount;
- (void)textColumnHorizontalSpanForBounds:(CGRect)bounds
                                 outInset:(CGFloat *)outInset
                                 outWidth:(CGFloat *)outWidth;
- (NSArray<NSNumber *> *)levelOneChapterTickFractions;

/* Word hit-testing supporting both 1-column and Landscape 2-column layouts. */
- (NSString *)wordAtPoint:(CGPoint)point
            inPageAtIndex:(NSInteger)globalPageIndex
                   bounds:(CGRect)bounds;

/*
 * Draws the paginated page directly into ctx (UIKit top-left origin coordinate system,
 * as provided by UIView drawRect: or UIGraphicsBeginImageContextWithOptions).
 */
- (void)drawPageAtIndex:(NSInteger)globalPageIndex
              inContext:(CGContextRef)ctx
                 bounds:(CGRect)bounds
             highlights:(NSArray<K93Highlight *> *)highlights;

/* Convenience renderer to UIImage (useful for snapshots & --self-test verification). */
- (UIImage *)renderPageToImageAtIndex:(NSInteger)globalPageIndex
                                scale:(CGFloat)scale
                           highlights:(NSArray<K93Highlight *> *)highlights;

/* Full-text case-insensitive search across all chapters. */
- (NSArray<K93SearchResult *> *)searchText:(NSString *)query maxResults:(NSInteger)maxResults;

/* Native iOS CoreText soft-hyphenation helpers (CFStringGetHyphenationLocationBeforeIndex, zero extra RAM). */
+ (NSString *)detectedHyphenationLocaleForText:(NSString *)sampleText
                                  languageHint:(NSString *)languageHint;
+ (NSString *)softHyphenatedString:(NSString *)text
                  localeIdentifier:(NSString *)localeIdentifier
                  outInsertedCount:(NSInteger *)outInsertedCount;

/* Releases cached inline images & framesetter state on memory warning. */
- (void)clearCaches;

@end
