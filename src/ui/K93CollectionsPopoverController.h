#import <UIKit/UIKit.h>
#import "K93OverlayViewController.h"
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93LibraryBrowseMode) {
    K93LibraryBrowseModeGrid        = 0,
    K93LibraryBrowseModeSeries      = 1,
    K93LibraryBrowseModeAuthors     = 2,
    K93LibraryBrowseModeCollections = 3,
    K93LibraryBrowseModeFolders     = 4
};

typedef NS_ENUM(NSInteger, K93LibraryStatusFilter) {
    K93LibraryStatusFilterAll      = 0,
    K93LibraryStatusFilterUnread   = 1,
    K93LibraryStatusFilterReading  = 2,
    K93LibraryStatusFilterFinished = 3
};

@interface K93CollectionsPopoverController : K93OverlayViewController

@property (nonatomic, assign) K93MediaScope selectedMediaScope;
@property (nonatomic, assign) K93LibraryBrowseMode selectedBrowseMode;
@property (nonatomic, assign) K93LibraryStatusFilter selectedStatusFilter;
@property (nonatomic, assign) BOOL groupSeriesEnabled;
@property (nonatomic, assign) int64_t selectedCollectionId; /* 0 = none */
@property (nonatomic, copy) NSArray<K93Collection *> *collections;

@property (nonatomic, copy, nullable) void (^onSelectMediaScope)(K93MediaScope scope);
@property (nonatomic, copy, nullable) void (^onSelectBrowseMode)(K93LibraryBrowseMode mode);
@property (nonatomic, copy, nullable) void (^onToggleGroupSeries)(BOOL enabled);
@property (nonatomic, copy, nullable) void (^onSelectStatusFilter)(K93LibraryStatusFilter filter);
@property (nonatomic, copy, nullable) void (^onSelectCollection)(K93Collection *collection);
@property (nonatomic, copy, nullable) void (^onRequestNewCollection)(void);
@property (nonatomic, copy, nullable) void (^onResetAllFilters)(void);

@end

NS_ASSUME_NONNULL_END
