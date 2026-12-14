#import <UIKit/UIKit.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

typedef NSArray<K93SearchResult *> * _Nonnull (^K93SearchHandlerBlock)(NSString *query);

@interface K93TOCBookmarksViewController : UIViewController

@property (nonatomic, copy, nullable) void (^onSelectTOCItem)(K93TOCItem *item);
@property (nonatomic, copy, nullable) void (^onSelectBookmark)(K93Bookmark *bookmark);
@property (nonatomic, copy, nullable) void (^onDeleteBookmark)(K93Bookmark *bookmark);
@property (nonatomic, copy, nullable) void (^onSelectHighlight)(K93Highlight *highlight);
@property (nonatomic, copy, nullable) void (^onDeleteHighlight)(K93Highlight *highlight);
@property (nonatomic, copy, nullable) K93SearchHandlerBlock searchHandler;
@property (nonatomic, copy, nullable) void (^onSelectSearchResult)(K93SearchResult *result);

- (instancetype)initWithTOCItems:(NSArray<K93TOCItem *> *)tocItems
                       bookmarks:(NSArray<K93Bookmark *> *)bookmarks
                      highlights:(NSArray<K93Highlight *> *)highlights
                   searchEnabled:(BOOL)searchEnabled;

@end

NS_ASSUME_NONNULL_END
