#import <UIKit/UIKit.h>
#import "K93InkCore.h"
#import "K93Database.h"

NS_ASSUME_NONNULL_BEGIN

@class K93InkOverlayView;

@interface K93InkVisiblePage : NSObject
@property (nonatomic, assign) NSInteger pageIndex;
@property (nonatomic, assign) CGRect pageRectInOverlay;     /* Displayed cropped page bounds in overlay coords */
@property (nonatomic, assign) CGRect fullPageRectInOverlay; /* Full uncropped page rect in overlay coords */
@property (nonatomic, assign) CGFloat basePageWidth;        /* Unzoomed full page width in pt (for RDP epsilon) */
@property (nonatomic, assign) CGFloat zoomScale;            /* Effective zoom scale (1.0 .. 8.0) */
@end

/*
 * Immediate single-finger draw/erase recognizer that yields immediately when a
 * second finger touches down so 2-finger pinch-zoom and 2-finger pan keep working.
 */
@interface K93InkDrawGestureRecognizer : UIGestureRecognizer
@property (nonatomic, weak, nullable) UIView *excludedView; /* e.g. K93InkToolbarView */
@property (nonatomic, assign, readonly) CGPoint currentLocationInView;
@end

@protocol K93InkOverlayViewDelegate <NSObject>
@optional
- (void)inkOverlayViewDidChangeStrokes:(K93InkOverlayView *)overlay;
- (void)inkOverlayViewDidBeginActiveStroke:(K93InkOverlayView *)overlay;
- (void)inkOverlayViewDidEndActiveStroke:(K93InkOverlayView *)overlay;
@end

/*
 * Viewport-Bounded Style-Bucketed Vector Ink Overlay (Blueprint Section 4.6).
 * - Zero bitmap canvas (~35 KB RAM from 1x to 8x zoom, contentsScale = 1.0).
 * - One CAShapeLayer per active (tool, color, pixel-width) style bucket.
 * - Highlighter buckets render with uniform group opacity = 0.32 and opaque strokeColor
 *   so self-overlapping passes never double-darken.
 * - Persists simplified K93INK01 strokes to SQLite v7 page_drawings with 25-step Undo/Redo.
 */
@interface K93InkOverlayView : UIView

@property (nonatomic, weak, nullable) id<K93InkOverlayViewDelegate> delegate;
@property (nonatomic, strong, nullable) K93Database *database; /* defaults to [K93Database sharedDatabase] */
@property (nonatomic, assign) int64_t bookId;

@property (nonatomic, assign) BOOL inkModeActive;
@property (nonatomic, assign) K93InkToolType activeTool;
@property (nonatomic, assign) uint32_t activeColorARGB;
@property (nonatomic, assign) CGFloat activeWidthNorm;

@property (nonatomic, assign, readonly) BOOL canUndo;
@property (nonatomic, assign, readonly) BOOL canRedo;
@property (nonatomic, assign, readonly) NSUInteger activeStyleBucketCount;
@property (nonatomic, assign, readonly) NSUInteger highlighterBucketCount;
@property (nonatomic, assign, readonly) NSUInteger penBucketCount;

/* Updates the 1..3 visible page projections (call on page change, scroll, zoom, and layout). */
- (void)updateVisiblePages:(NSArray<K93InkVisiblePage *> *)visiblePages;

/* Reloads cached strokes for currently visible pages from SQLite and rebuilds style buckets. */
- (void)reloadVisiblePagesFromDatabase;

/* Returns number of committed strokes currently cached/present on pageIndex. */
- (NSUInteger)strokeCountForPageIndex:(NSInteger)pageIndex;

/* Programmatic / gesture-driven stroke input in overlay coordinates. */
- (void)beginStrokeAtOverlayPoint:(CGPoint)point;
- (void)continueStrokeAtOverlayPoint:(CGPoint)point;
- (void)endStrokeAtOverlayPoint:(CGPoint)point;
- (void)cancelActiveStroke;

/* Hook for K93InkDrawGestureRecognizer target-action wiring. */
- (void)handleDrawGesture:(K93InkDrawGestureRecognizer *)recognizer;

/* Undo / Redo / Clear operations persisted to SQLite v7. */
- (BOOL)performUndo;
- (BOOL)performRedo;
- (BOOL)clearStrokesOnPageIndex:(NSInteger)pageIndex;

/* Memory warning hygiene: prunes off-screen page caches and scratch buffers. */
- (void)handleMemoryWarning;

@end

NS_ASSUME_NONNULL_END
