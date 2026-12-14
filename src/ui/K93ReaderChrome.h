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
@end

@interface K93ReaderChrome : NSObject <UIGestureRecognizerDelegate>

@property (nonatomic, weak, nullable) id<K93ReaderChromeDelegate> delegate;
@property (nonatomic, assign, readonly, getter=isHUDVisible) BOOL hudVisible;
@property (nonatomic, assign) BOOL footerVisible;
@property (nonatomic, assign) BOOL rightToLeft;
@property (nonatomic, assign) BOOL showHighlightButton;
@property (nonatomic, assign) BOOL currentPageBookmarked;

@property (nonatomic, strong, readonly) UIView *topBar;
@property (nonatomic, strong, readonly) UIView *bottomScrubBar;
@property (nonatomic, strong, readonly) UIView *footerBar;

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

- (void)setHUDVisible:(BOOL)visible animated:(BOOL)animated;
- (void)toggleHUDAnimated:(BOOL)animated;

/* Show a brief translucent status toast pill (e.g., "Bookmark added", "Synced 42%"). */
- (void)showToastMessage:(NSString *)message;

/* Expose tap gesture so scrollView double-tap zoom can require it to fail cleanly. */
@property (nonatomic, strong, readonly, nullable) UITapGestureRecognizer *tapRecognizer;

@end

NS_ASSUME_NONNULL_END
