#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import "K93BookModel.h"

@interface K93TextLayoutConfig : NSObject <NSCopying>
@property (nonatomic, copy) NSString *fontFamily;
@property (nonatomic, assign) CGFloat fontSize;
@property (nonatomic, assign) CGFloat lineHeight;
@property (nonatomic, assign) CGFloat marginHorizontal;
@property (nonatomic, assign) CGFloat marginVertical;
@property (nonatomic, assign) K93TextAlignment alignment;
@property (nonatomic, assign) K93ThemeMode themeMode;
@property (nonatomic, assign) CGSize viewportSize;
@property (nonatomic, strong) UIColor *textColor;
@property (nonatomic, strong) UIColor *backgroundColor;
@property (nonatomic, strong) UIColor *accentColor;
@property (nonatomic, strong) UIColor *codeBackgroundColor;
@property (nonatomic, strong) UIColor *mutedTextColor;

+ (instancetype)configFromSettings:(K93BookSettings *)settings viewportSize:(CGSize)viewportSize;
+ (NSArray<NSString *> *)availableFontFamilies;
@end

@interface K93PageSlice : NSObject
@property (nonatomic, assign) NSInteger globalPageIndex;
@property (nonatomic, assign) NSInteger chapterIndex;
@property (nonatomic, assign) NSInteger pageIndexInChapter;
@property (nonatomic, assign) NSRange attributedRange;   /* UTF-16 range inside chapter attributedString */
@property (nonatomic, assign) NSInteger globalCharOffset; /* cumulative UTF-16 char offset across document */
@property (nonatomic, assign) NSInteger globalCharLength;
@property (nonatomic, copy) NSString *chapterTitle;
@end

/*
 * Native CoreText (CTFramesetter) paginator & renderer for EPUB, Markdown, and TXT.
 * Supports dynamic reflow with exact charOffset <-> pageIndex preservation,
 * inline image attachments, highlight overlays, and full-text search.
 */
@interface K93CoreTextPaginator : NSObject

@property (nonatomic, readonly, strong) K93TextDocument *document;
@property (nonatomic, readonly, strong) K93TextLayoutConfig *layoutConfig;
@property (nonatomic, readonly) NSInteger totalPageCount;
@property (nonatomic, readonly) NSInteger totalCharacterCount;

- (instancetype)initWithDocument:(K93TextDocument *)document;

/* Rebuilds attributed strings and page slices for the given layout config. */
- (void)paginateWithConfig:(K93TextLayoutConfig *)config;

- (K93PageSlice *)pageSliceAtIndex:(NSInteger)globalPageIndex;
- (NSInteger)globalPageIndexForChapter:(NSInteger)chapterIndex charOffsetInChapter:(NSInteger)offset;
- (NSInteger)globalPageIndexForGlobalCharOffset:(NSInteger)globalCharOffset;
- (NSInteger)globalCharOffsetForPageIndex:(NSInteger)globalPageIndex;

- (NSAttributedString *)attributedStringForChapter:(NSInteger)chapterIndex;
- (NSString *)excerptForPageIndex:(NSInteger)globalPageIndex maxLength:(NSInteger)maxLength;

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

/* Releases cached inline images & framesetter state on memory warning. */
- (void)clearCaches;

@end
