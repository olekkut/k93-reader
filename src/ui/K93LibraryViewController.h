#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93CollectionsPopoverController.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93LibraryViewController : UIViewController

@property (nonatomic, assign, readonly) BOOL isGridMode;
@property (nonatomic, assign, readonly) K93SortOrder sortOrder;
@property (nonatomic, assign, readonly) K93MediaScope activeMediaScope;
@property (nonatomic, assign, readonly) K93LibraryBrowseMode browseMode;
@property (nonatomic, assign, readonly) K93LibraryStatusFilter activeStatusFilter;
@property (nonatomic, assign, readonly) BOOL groupSeriesEnabled;
@property (nonatomic, assign, readonly) BOOL isSelectionMode;
@property (nonatomic, assign, readonly) NSUInteger selectedBookCount;
@property (nonatomic, copy, readonly) NSString *searchQuery;
@property (nonatomic, copy, readonly) NSString *leftPillTitle;
@property (nonatomic, assign) CGFloat bottomContentInset;

/* Notifies K93RootShellViewController whenever leftPillTitle or selection count/mode changes. */
@property (nonatomic, copy, nullable) void (^onShellStateChanged)(void);

- (void)reloadLibraryFromDisk;
- (void)reloadBooksFromDatabase;

/* Shell-invoked actions */
- (void)presentCollectionsPopoverFromHostView:(nullable UIView *)hostView;
- (void)setSearchQueryText:(NSString *)query;
- (void)toggleGridListMode;
- (void)setSortOrderAndReload:(K93SortOrder)order;
- (void)enterSelectionMode;
- (void)exitSelectionMode;
- (void)toggleSelectAllBooks;
- (void)triggerBatchCollectionFromView:(nullable UIView *)sourceView rect:(CGRect)rect;
- (void)triggerBatchStatusFromView:(nullable UIView *)sourceView rect:(CGRect)rect;
- (void)triggerBatchDeleteFromView:(nullable UIView *)sourceView rect:(CGRect)rect;

/* Shared book launch & context menu actions (reused by Home tab) */
- (void)openBook:(nullable K93Book *)book;
- (void)presentAudiobookSheetForBook:(K93Book *)book;
- (void)showBookActionSheetForBook:(K93Book *)book
                        sourceRect:(CGRect)sourceRect
                        sourceView:(nullable UIView *)sourceView;
- (void)openKoSyncSettings;

@end

NS_ASSUME_NONNULL_END
