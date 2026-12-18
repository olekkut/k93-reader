#import <UIKit/UIKit.h>
#import "K93OverlayViewController.h"
#import "K93CustomizeSheetViewController.h"
#import "K93LineGuideOverlayView.h"
#import "K93BookModel.h"
#import "K93TapZoneConfig.h"
#import "K93PageStageMath.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * Primary Reader Sheet: Themes & Settings (v1.0.0).
 * 542 x 268 px bottom floating specular glass card, centered 16 px above bottom edge,
 * with clearScrim = YES (0% dim, 100% sharp unblurred book page behind the card) and
 * clipped card-only frosted backdrop freed immediately on dismiss or rotation.
 *
 * Row 1 (44 px): [ A- | A+ ] stepper (or [ Fit Width | Fit Page ] on PDF/DjVu/CBZ),
 *                quick pills [ Scroll ] & [ Line Guide ], circular Close button.
 * Row 2 (36 px): Full-width brightness slider (UIScreen.mainScreen.brightness) + sun glyphs.
 * Row 3 (68 px): Five integer-snapped 94 x 68 px visual Aa theme preview cards.
 * Row 4 (44 px): Wide [ Customize ] button.
 */
@interface K93SettingsPanel : K93OverlayViewController

@property (nonatomic, strong, readonly) UIButton *scrollToggleButton;
@property (nonatomic, strong, readonly) UIButton *lineGuideButton;
@property (nonatomic, strong, readonly) UIButton *customizeButton;

@property (nonatomic, copy, nullable) K93SettingsChangedBlock onSettingsChanged;

/* Reading progress bar toggle state & callback (Text/PDF/CBZ). */
@property (nonatomic, assign) BOOL showProgressBar;
@property (nonatomic, copy, nullable) void (^onProgressBarChanged)(BOOL showProgressBar);

/* Remember Per-Book toggle state & callback (forwarded to Customize sheet). */
@property (nonatomic, assign) BOOL rememberPerBook;
@property (nonatomic, copy, nullable) void (^onRememberPerBookChanged)(BOOL rememberPerBook);

/* PDF/DjVu manual crop editor & study settings reset callbacks. */
@property (nonatomic, copy, nullable) void (^onRequestManualCrop)(void);
@property (nonatomic, copy, nullable) void (^onResetStudySettings)(void);

/* Tap-Zone profile state & callback (forwarded to Customize sheet). */
@property (nonatomic, assign) K93TapProfile tapProfile;
@property (nonatomic, copy, nullable) void (^onTapProfileChanged)(K93TapProfile profile);

/* Right Screen-Edge Gesture preference (forwarded to Customize sheet). */
@property (nonatomic, assign) K93RightEdgeGesture rightEdgeGesture;
@property (nonatomic, copy, nullable) void (^onRightEdgeGestureChanged)(K93RightEdgeGesture mode);

/* v0.9.0 Page Turn Mode (Instant / Slide / Scroll) & Line Guide dimming level. */
@property (nonatomic, assign) K93PageTurnMode pageTurnMode;
@property (nonatomic, copy, nullable) void (^onPageTurnModeChanged)(K93PageTurnMode mode);

@property (nonatomic, assign) K93LineGuideLevel lineGuideLevel;
@property (nonatomic, copy, nullable) void (^onLineGuideLevelChanged)(K93LineGuideLevel level);

- (instancetype)initWithSettings:(K93BookSettings *)settings mode:(K93SettingsPanelMode)mode;

/* Presents the 542 x 268 px bottom floating glass sheet (backwards-compatible entry points). */
- (void)presentAsPopoverFromViewController:(UIViewController *)presenter
                                sourceView:(UIView *)sourceView
                                sourceRect:(CGRect)sourceRect;

- (void)presentAsFloatingCardFromViewController:(UIViewController *)presenter
                                     anchorRect:(CGRect)anchorRect;

- (void)dismissFloatingCardAnimated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END
