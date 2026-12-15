#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

typedef NSArray<K93SearchResult *> * _Nonnull (^K93SearchHandlerBlock)(NSString *query);

@interface K93TOCBookmarksViewController : UIViewController

@property (nonatomic, copy, nullable) void (^onSelectTOCItem)(K93TOCItem *item);
@property (nonatomic, copy, nullable) void (^onSelectBookmark)(K93Bookmark *bookmark);
@property (nonatomic, copy, nullable) void (^onDeleteBookmark)(K93Bookmark *bookmark);
@property (nonatomic, copy, nullable) void (^onSelectHighlight)(K93Highlight *highlight);
@property (nonatomic, copy, nullable) void (^onDeleteHighlight)(K93Highlight *highlight);
@property (nonatomic, copy, nullable) void (^onSelectAudioNote)(K93AudioNote *audioNote);
@property (nonatomic, copy, nullable) void (^onDeleteAudioNote)(K93AudioNote *audioNote);
@property (nonatomic, copy, nullable) K93SearchHandlerBlock searchHandler;
@property (nonatomic, copy, nullable) void (^onSelectSearchResult)(K93SearchResult *result);
@property (nonatomic, copy, nullable) void (^onSelectSearchResultWithQuery)(K93SearchResult *result, NSString *query);
@property (nonatomic, copy, readonly) NSString *activeSearchQuery;

/* v0.3.0 / v0.5.0 optional styling, audio notes & initial state */
@property (nonatomic, strong, nullable) K93Theme *theme;
@property (nonatomic, assign) NSInteger initialSegmentIndex;   /* 0=Contents, 1=Bookmarks, 2=Highlights/Audio Notes, 3=Search */
@property (nonatomic, assign) NSInteger currentChapterIndex;   /* -1 if unknown */
@property (nonatomic, assign) NSInteger currentPageIndex;      /* -1 if unknown */
@property (nonatomic, assign) BOOL isAudiobookMode;

- (instancetype)initWithTOCItems:(NSArray<K93TOCItem *> *)tocItems
                       bookmarks:(NSArray<K93Bookmark *> *)bookmarks
                      highlights:(NSArray<K93Highlight *> *)highlights
                   searchEnabled:(BOOL)searchEnabled;

- (instancetype)initWithTOCItems:(NSArray<K93TOCItem *> *)tocItems
                       bookmarks:(NSArray<K93Bookmark *> *)bookmarks
                      highlights:(NSArray<K93Highlight *> *)highlights
                      audioNotes:(nullable NSArray<K93AudioNote *> *)audioNotes
                   searchEnabled:(BOOL)searchEnabled;

@end

NS_ASSUME_NONNULL_END
