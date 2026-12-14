#import <UIKit/UIKit.h>
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

@class K93ReaderChrome;

@protocol K93ReaderChromeDelegate <NSObject>
- (void)readerChromeDidRequestPreviousPage:(K93ReaderChrome *)chrome;
- (void)readerChromeDidRequestNextPage:(K93ReaderChrome *)chrome;
- (void)readerChrome:(K93ReaderChrome *)chrome didScrubToPageIndex:(NSInteger)pageIndex;
- (void)readerChromeDidTapBack:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapTOC:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapSettings:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapBookmark:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapSync:(K93ReaderChrome *)chrome;
@optional
- (void)readerChromeDidTapHighlight:(K93ReaderChrome *)chrome;
- (void)readerChrome:(K93ReaderChrome *)chrome didToggleHUD:(BOOL)visible;
- (BOOL)readerChromeShouldHandleGestures:(K93ReaderChrome *)chrome;

/* v0.3.0 optional callbacks (100% backwards-compatible) */
- (void)readerChromeDidTapSearch:(K93ReaderChrome *)chrome;
- (void)readerChrome:(K93ReaderChrome *)chrome didSelectThemeMode:(K93ThemeMode)themeMode;
- (void)readerChromeDidRequestGoToPage:(K93ReaderChrome *)chrome;
- (nullable NSString *)readerChrome:(K93ReaderChrome *)chrome previewSubtitleForPageIndex:(NSInteger)pageIndex;

/* v0.4.0 optional callbacks */
- (void)readerChromeDidTapDictionary:(K93ReaderChrome *)chrome;
@end

@interface K93ReaderChrome : NSObject <UIGestureRecognizerDelegate>

@property (nonatomic, weak, nullable) id<K93ReaderChromeDelegate> delegate;
@property (nonatomic, assign, readonly, getter=isHUDVisible) BOOL hudVisible;
@property (nonatomic, assign) BOOL footerVisible;
@property (nonatomic, assign) BOOL showProgressBar;
@property (nonatomic, assign) BOOL rightToLeft;
@property (nonatomic, assign) BOOL showHighlightButton;
@property (nonatomic, assign) BOOL showSearchButton;
@property (nonatomic, assign) BOOL showDictionaryButton;
@property (nonatomic, assign) BOOL showSyncButton;
@property (nonatomic, assign) BOOL currentPageBookmarked;
@property (nonatomic, assign) BOOL totalPagesApproximate;

@property (nonatomic, strong, readonly) UIView *topBar;
@property (nonatomic, strong, readonly) UIView *bottomScrubBar;
@property (nonatomic, strong, readonly) UIView *footerBar;
@property (nonatomic, strong, readonly, nullable) UIButton *settingsButton;
@property (nonatomic, strong, readonly, nullable) UIButton *syncButton;
@property (nonatomic, strong, readonly, nullable) UIButton *dictionaryButton;

/* Attach chrome subviews and tap/swipe/left-edge-brightness gesture recognizers to hostView. */
- (void)attachToView:(UIView *)hostView;
- (void)detach;

/* Call from viewDidLayoutSubviews on every layout/rotation. */
- (void)layoutInBounds:(CGRect)bounds;

- (void)applyTheme:(K93Theme *)theme;
- (void)setBookTitle:(NSString *)title;
- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
           chapterTitle:(nullable NSString *)chapterTitle;
- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
          isApproximate:(BOOL)approximate
           chapterTitle:(nullable NSString *)chapterTitle;

- (void)setHUDVisible:(BOOL)visible animated:(BOOL)animated;
- (void)toggleHUDAnimated:(BOOL)animated;

/* Anchor rect of the top-right Aa button in hostView coordinates (for floating K93SettingsPanel). */
- (CGRect)settingsButtonRectInHostView;

/* Show a brief translucent status toast pill (e.g., "Bookmark added", "Synced 42%"). */
- (void)showToastMessage:(NSString *)message;

/* Helper to build a standard Quick Jump ("Go to Page...") alert for any reader VC. */
+ (UIAlertController *)goToPageAlertWithCurrentPage:(NSInteger)currentPage
                                         totalPages:(NSInteger)totalPages
                                          onConfirm:(void (^)(NSInteger pageIndex))onConfirm;

/* Expose tap gesture so scrollView double-tap zoom can require it to fail cleanly. */
@property (nonatomic, strong, readonly, nullable) UITapGestureRecognizer *tapRecognizer;

@end

NS_ASSUME_NONNULL_END
