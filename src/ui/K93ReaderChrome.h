#import <UIKit/UIKit.h>
#import "K93Theme.h"
#import "K93TapZoneConfig.h"
#import "K93LineGuideOverlayView.h"
#import "K93OverlayViewController.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const K93TapProfileDidChangeNotification;
FOUNDATION_EXPORT NSString *const K93RightEdgeGestureDidChangeNotification;

typedef NS_ENUM(NSInteger, K93FooterDisplayMode) {
    K93FooterDisplayModeFull    = 0, /* 2px chapter-tick track + 11pt tabular metadata row */
    K93FooterDisplayModeBarOnly = 1, /* 2px chapter-tick track only */
    K93FooterDisplayModeHidden  = 2  /* hidden (tap bottom 24pt band to restore Full) */
};

typedef NS_ENUM(NSInteger, K93SelectionAction) {
    K93SelectionActionHighlightColor0 = 0,
    K93SelectionActionHighlightColor1 = 1,
    K93SelectionActionHighlightColor2 = 2,
    K93SelectionActionHighlightColor3 = 3,
    K93SelectionActionNote            = 4,
    K93SelectionActionSentence        = 5,
    K93SelectionActionRange           = 6,
    K93SelectionActionDefine          = 7,
    K93SelectionActionCopy            = 8,
    K93SelectionActionDelete          = 9
};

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

/* v0.5.0 optional callbacks */
- (void)readerChrome:(K93ReaderChrome *)chrome didChangeFooterDisplayMode:(K93FooterDisplayMode)mode;

/* v0.6.0 optional callbacks (Jump-Back + Selection Action Menu) */
- (void)readerChromeDidTapJumpBack:(K93ReaderChrome *)chrome;
- (void)readerChromeDidDismissJumpBack:(K93ReaderChrome *)chrome;
- (void)readerChrome:(K93ReaderChrome *)chrome didSelectTextAction:(K93SelectionAction)action;
- (void)readerChromeDidCancelRangeSelection:(K93ReaderChrome *)chrome;

/* v0.7.0 optional callbacks (Paired Audiobook) */
- (void)readerChromeDidTapAudio:(K93ReaderChrome *)chrome;

/* v0.8.0 optional callbacks (Right-Edge Gesture & Tap Notification) */
- (void)readerChrome:(K93ReaderChrome *)chrome didStepFontSize:(NSInteger)stepDelta;
- (void)readerChromeDidTapPage:(K93ReaderChrome *)chrome;

/* v0.9.0 Whisper-Quiet Floating HUD optional callbacks */
- (void)readerChromeDidTapMore:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapHighlightsList:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapLineGuide:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapBookDetails:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapManualCrop:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapArticleFlow:(K93ReaderChrome *)chrome;
- (void)readerChromeDidTapScanEnhance:(K93ReaderChrome *)chrome;
- (void)readerChromeDidRequestPreviousChapter:(K93ReaderChrome *)chrome;
- (void)readerChromeDidRequestNextChapter:(K93ReaderChrome *)chrome;

/* v1.0.0 optional callbacks (Vector Ink) */
- (void)readerChromeDidTapInk:(K93ReaderChrome *)chrome;
@end

@interface K93ReaderChrome : NSObject <UIGestureRecognizerDelegate>

@property (nonatomic, weak, nullable) id<K93ReaderChromeDelegate> delegate;
/* Optional presenter VC used to display the built-in More K93ThemedMenuController automatically. */
@property (nonatomic, weak, nullable) UIViewController *presenterViewController;

@property (nonatomic, assign, readonly, getter=isHUDVisible) BOOL hudVisible;
@property (nonatomic, assign, readonly, getter=isScrubberExpanded) BOOL scrubberExpanded;
@property (nonatomic, assign) BOOL footerVisible;
@property (nonatomic, assign) K93FooterDisplayMode footerDisplayMode;
@property (nonatomic, assign) BOOL showProgressBar;
@property (nonatomic, assign) BOOL rightToLeft;
@property (nonatomic, assign) BOOL showHighlightButton;
@property (nonatomic, assign) BOOL showSearchButton;
@property (nonatomic, assign) BOOL showDictionaryButton;
@property (nonatomic, assign) BOOL showSyncButton;
@property (nonatomic, assign) BOOL showAudioButton;
@property (nonatomic, assign) BOOL showInkButton;     /* YES on PDF/DjVu to show Ink / Draw circular HUD button + More item */
@property (nonatomic, assign) BOOL inkModeActive;     /* YES while freehand vector ink mode is active */
@property (nonatomic, assign) BOOL showDocumentTools; /* YES on PDF/DjVu to show Crop/Flow/Scan in More menu */
@property (nonatomic, assign) BOOL horizontalSwipesEnabled; /* default YES; set NO when Slide/Scroll handles horizontal pan */
@property (nonatomic, assign) K93LineGuideLevel lineGuideLevel;
@property (nonatomic, assign) K93TapProfile tapProfile;
@property (nonatomic, assign) K93RightEdgeGesture rightEdgeGesture;
@property (nonatomic, assign) BOOL currentPageBookmarked;
@property (nonatomic, assign) BOOL totalPagesApproximate;
@property (nonatomic, assign) BOOL repaginating;

/* Transparent floating HUD containers (no full-width solid top/bottom bars in v0.9.0). */
@property (nonatomic, strong, readonly) UIView *topBar;
@property (nonatomic, strong, readonly) UIView *bottomScrubBar;
@property (nonatomic, strong, readonly) UIView *footerBar;
@property (nonatomic, strong, readonly, nullable) UIButton *settingsButton;
@property (nonatomic, strong, readonly, nullable) UIButton *moreButton;
@property (nonatomic, strong, readonly, nullable) UIButton *syncButton;
@property (nonatomic, strong, readonly, nullable) UIButton *dictionaryButton;
@property (nonatomic, strong, readonly, nullable) UIButton *audioButton;
@property (nonatomic, strong, readonly, nullable) UIButton *inkButton;

/* Global persisted tap-zone profile & right-edge gesture helpers (NSUserDefaults). */
+ (K93TapProfile)savedTapProfile;
+ (void)setSavedTapProfile:(K93TapProfile)profile;
+ (K93RightEdgeGesture)savedRightEdgeGesture;
+ (void)setSavedRightEdgeGesture:(K93RightEdgeGesture)mode;

/* Chapter-tick footer state */
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *chapterTickPositions;
@property (nonatomic, assign, readonly) CGFloat footerColumnInset;
@property (nonatomic, assign, readonly) CGFloat footerColumnWidth;

/* Attach chrome subviews and tap/swipe/edge gesture recognizers to hostView. */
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
- (void)updatePageIndex:(NSInteger)pageIndex
             totalPages:(NSInteger)totalPages
          isApproximate:(BOOL)approximate
          chapterNumber:(NSInteger)chapterNumber /* 1-based, <= 0 to omit "Ch N | " */
           chapterTitle:(nullable NSString *)chapterTitle;

/* Level-1 TOC chapter tick fractions in 0.0..1.0 for the 24pt chapter-tick footer. */
- (void)setChapterTickPositions:(nullable NSArray<NSNumber *> *)fractions;

/* Align footer track & metadata strictly to active text column. */
- (void)setFooterColumnHorizontalInset:(CGFloat)inset width:(CGFloat)width;

/* Cycles footer display mode: Full -> Bar Only -> Hidden -> Full. */
- (void)cycleFooterDisplayMode;

- (void)setHUDVisible:(BOOL)visible animated:(BOOL)animated;
- (void)toggleHUDAnimated:(BOOL)animated;
- (void)setScrubberExpanded:(BOOL)expanded animated:(BOOL)animated;

/* Anchor rect of the bottom-right circular Aa button in hostView coordinates. */
- (CGRect)settingsButtonRectInHostView;
- (CGRect)moreButtonRectInHostView;

/* Show a brief translucent status toast pill (e.g., "Bookmark added", "Synced 42%"). */
- (void)showToastMessage:(NSString *)message;

/*
 * Themed Go-to-Page prompt (replaces legacy system alert).
 * Presents K93ThemedPromptController with UIKeyboardTypeNumberPad and dark keyboard in dark themes.
 */
+ (K93ThemedPromptController *)presentGoToPagePromptFrom:(UIViewController *)presenter
                                             currentPage:(NSInteger)currentPage
                                              totalPages:(NSInteger)totalPages
                                                   theme:(nullable K93Theme *)theme
                                               onConfirm:(void (^)(NSInteger pageIndex))onConfirm;

/* Expose tap gesture so scrollView double-tap zoom can require it to fail cleanly. */
@property (nonatomic, strong, readonly, nullable) UITapGestureRecognizer *tapRecognizer;

/* Jump-Back state (circular top-right HUD button + optional compact return pill) */
@property (nonatomic, assign, readonly, getter=isJumpBackPillVisible) BOOL jumpBackPillVisible;
@property (nonatomic, assign, readonly) NSInteger jumpBackTargetPageIndex;

- (void)showJumpBackPillForPageIndex:(NSInteger)pageIndex;
- (void)showJumpBackPillForPageIndex:(NSInteger)pageIndex
                         customTitle:(nullable NSString *)customTitle
                       actionHandler:(nullable void (^)(void))actionHandler;
- (void)hideJumpBackPillAnimated:(BOOL)animated;

/* Upgraded Floating Vertical Selection Action Menu & Two-Tap Range Selection Banner */
@property (nonatomic, assign, readonly, getter=isSelectionBarVisible) BOOL selectionBarVisible;
@property (nonatomic, assign, readonly, getter=isRangeBannerVisible) BOOL rangeBannerVisible;

- (void)showSelectionBarAnchoredToRect:(CGRect)anchorRectInHostView
                            showDefine:(BOOL)showDefine
                     existingHighlight:(BOOL)isExistingHighlight
                    selectedColorIndex:(NSInteger)selectedColorIndex;
- (void)hideSelectionBarAnimated:(BOOL)animated;

- (void)showRangeSelectionBannerWithMessage:(nullable NSString *)message;
- (void)hideRangeSelectionBannerAnimated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END
