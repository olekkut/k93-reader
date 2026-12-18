#import <UIKit/UIKit.h>
#import "K93InkCore.h"
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT const CGFloat kK93InkToolbarWidth;  /* 422.0 px */
FOUNDATION_EXPORT const CGFloat kK93InkToolbarHeight; /* 48.0 px */

@class K93InkToolbarView;

@protocol K93InkToolbarViewDelegate <NSObject>
@optional
- (void)inkToolbar:(K93InkToolbarView *)toolbar didSelectTool:(K93InkToolType)tool;
- (void)inkToolbar:(K93InkToolbarView *)toolbar didSelectColorARGB:(uint32_t)colorARGB;
- (void)inkToolbar:(K93InkToolbarView *)toolbar didSelectWidthNorm:(CGFloat)widthNorm widthIndex:(NSInteger)widthIndex;
- (void)inkToolbarDidTapUndo:(K93InkToolbarView *)toolbar;
- (void)inkToolbarDidTapRedo:(K93InkToolbarView *)toolbar;
- (void)inkToolbarDidTapClear:(K93InkToolbarView *)toolbar;
- (void)inkToolbarDidTapDone:(K93InkToolbarView *)toolbar;
@end

/*
 * Floating 422x48 px Specular Glass Vector Ink Toolbar Pill (Blueprint Section 3.1 & 4.6).
 * Uses pre-baked 9-slice specular glass with zero live blur views, zero drop shadows, and crisp 1x CoreGraphics icons.
 * Provides Pen, Highlighter, Eraser, 5 ink colors (Black/Ink, Crimson, Cobalt, Forest, Amber),
 * 3 widths (Fine, Med, Bold), Undo, Redo, Clear, and Done.
 */
@interface K93InkToolbarView : UIView

@property (nonatomic, weak, nullable) id<K93InkToolbarViewDelegate> delegate;

@property (nonatomic, assign) K93InkToolType selectedTool;
@property (nonatomic, assign) NSInteger selectedColorIndex; /* 0..4 */
@property (nonatomic, assign) NSInteger selectedWidthIndex; /* 0=Fine, 1=Med, 2=Bold */
@property (nonatomic, assign, readonly) uint32_t selectedColorARGB;
@property (nonatomic, assign, readonly) CGFloat selectedWidthNorm;

@property (nonatomic, assign) BOOL canUndo;
@property (nonatomic, assign) BOOL canRedo;
@property (nonatomic, assign) BOOL canClear;

@property (nonatomic, strong, readonly) UIButton *penButton;
@property (nonatomic, strong, readonly) UIButton *highlighterButton;
@property (nonatomic, strong, readonly) UIButton *eraserButton;
@property (nonatomic, strong, readonly) UIButton *colorButton;
@property (nonatomic, strong, readonly) UIButton *widthButton;
@property (nonatomic, strong, readonly) UIButton *undoButton;
@property (nonatomic, strong, readonly) UIButton *redoButton;
@property (nonatomic, strong, readonly) UIButton *clearButton;
@property (nonatomic, strong, readonly) UIButton *doneButton;

+ (NSArray<NSNumber *> *)presetColorARGBValues;
+ (NSArray<NSString *> *)presetColorNames;
+ (CGFloat)normalizedWidthForTool:(K93InkToolType)tool widthIndex:(NSInteger)widthIndex;

- (instancetype)initWithTheme:(nullable K93Theme *)theme;
- (void)applyTheme:(K93Theme *)theme;
- (void)dismissPickerTray;

@end

NS_ASSUME_NONNULL_END
