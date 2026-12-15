#import <UIKit/UIKit.h>
#import "K93PageStageMath.h"
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93PageTurnModeDidChangeNotification;

@class K93PageStageController;

@protocol K93PageStageDataSource <NSObject>
- (NSInteger)numberOfPagesInPageStage:(K93PageStageController *)stage;
- (UIView *)pageStage:(K93PageStageController *)stage createPageViewForSlot:(NSInteger)slotIndex;
- (void)pageStage:(K93PageStageController *)stage
     bindPageView:(UIView *)pageView
      toPageIndex:(NSInteger)pageIndex;
@optional
/* Called immediately before a slot view is detached from superview (clear tiledLayer.delegate = nil here). */
- (void)pageStage:(K93PageStageController *)stage
   unbindPageView:(UIView *)pageView
    fromPageIndex:(NSInteger)pageIndex;
@end

@protocol K93PageStageDelegate <NSObject>
@optional
- (void)pageStage:(K93PageStageController *)stage didChangeCurrentPageIndex:(NSInteger)pageIndex;
- (void)pageStageWillBeginInteractiveScroll:(K93PageStageController *)stage;
- (void)pageStageDidEndInteractiveScroll:(K93PageStageController *)stage;
@end

/*
 * 3-Slot Recycled Page Stage Controller (Blueprint Section 4.5).
 * Unifies Instant, 60-FPS 2D Paper-Slide (paging UIScrollView + 12x1px 48B edge gradient strip,
 * zero CoreAnimation shadows), and Continuous Vertical Scroll across Reflowable CoreText, PDF, DjVu, and CBZ.
 * Hard invariant: strictly <= 3 page views allocated and attached at any instant.
 */
@interface K93PageStageController : NSObject <UIScrollViewDelegate>

@property (nonatomic, weak, nullable) id<K93PageStageDataSource> dataSource;
@property (nonatomic, weak, nullable) id<K93PageStageDelegate> delegate;

@property (nonatomic, strong, readonly) UIView *stageView;
@property (nonatomic, strong, readonly) UIScrollView *scrollView;

@property (nonatomic, assign) K93PageTurnMode turnMode;
@property (nonatomic, assign) BOOL rightToLeft;
@property (nonatomic, assign) CGFloat verticalPageGap;
@property (nonatomic, assign) BOOL interactiveScrollEnabled;

@property (nonatomic, assign, readonly) NSInteger currentPageIndex;
@property (nonatomic, assign, readonly) NSInteger totalPageCount;
@property (nonatomic, assign, readonly) NSInteger residentSlotCount;
@property (nonatomic, assign, readonly) NSInteger peakResidentSlotCount;

/* Global persisted turn-mode preference (NSUserDefaults). */
+ (K93PageTurnMode)savedPageTurnMode;
+ (void)setSavedPageTurnMode:(K93PageTurnMode)mode;

- (instancetype)initWithFrame:(CGRect)frame;

- (void)applyTheme:(K93Theme *)theme;
- (void)layoutInFrame:(CGRect)frame;

/* Reloads total page count from dataSource and rebinds active slots around pageIndex. */
- (void)reloadDataAndGoToPage:(NSInteger)pageIndex;

/* Updates totalPageCount without tearing down unchanged resident slots. */
- (void)updateTotalPageCount:(NSInteger)totalPages currentPageIndex:(NSInteger)pageIndex;

/* Navigates to pageIndex. In Slide mode, +/-1 page step animates smoothly when animated == YES. */
- (void)goToPageIndex:(NSInteger)pageIndex animated:(BOOL)animated;

/* Re-invokes bindPageView:toPageIndex: for all currently resident slots (e.g., after theme/highlight change). */
- (void)rebindResidentPages;

/* Memory warning hygiene: immediately evicts & detaches all non-current slots. */
- (void)evictNonCurrentSlotsForMemoryWarning;

/* Evicts & detaches all resident slots (call on dealloc / teardown). */
- (void)evictAllSlots;

/* Returns the active UIView bound to currentPageIndex (or nil if none). */
- (nullable UIView *)currentPageView;

/* Returns the UIView currently bound to pageIndex, or nil if not resident. */
- (nullable UIView *)pageViewForPageIndex:(NSInteger)pageIndex;

/* Returns all currently resident UIViews (count is always <= 3). */
- (NSArray<UIView *> *)residentPageViews;

/* Drives the exact vertical scroll recycle path synchronously (used by layout and self-test). */
- (void)applyScrollOffsetY:(CGFloat)offsetY notifyDelegate:(BOOL)notify;

@end

NS_ASSUME_NONNULL_END
